# frozen_string_literal: true

# A stand-in for the backup bucket at the HTTP level, so the real SDK builds and signs every
# request. It answers only the five calls the backup may make; anything else fails the
# example. Shapes and rules are from the Amazon S3 API Reference (GetObjectLockConfiguration,
# CreateMultipartUpload, UploadPart, CompleteMultipartUpload, AbortMultipartUpload; read
# through the API model of aws-sdk-s3 1.218.0, on 2026-12-24): a part whose checksum doesn't match is
# refused, and an object exists only once its upload is completed.
class BackupBucket
  LOCKED = '<Rule><DefaultRetention><Mode>COMPLIANCE</Mode><Days>365</Days></DefaultRetention></Rule>'

  attr_accessor :lock, :refuse
  attr_reader :objects, :calls, :aborted, :part_sizes

  def initialize
    @lock = "<ObjectLockEnabled>Enabled</ObjectLockEnabled>#{LOCKED}"
    @objects = {}
    @calls = []
    @aborted = []
    @part_sizes = []
    @uploads = {}
    @hooks = {}
  end

  # Runs the block when a call arrives, before it is answered.
  def on(call, &block)
    @hooks[call] = block
  end

  def answer(request)
    query = Rack::Utils.parse_query(request.uri.query)
    call = name_of(request.method, query)
    key = request.uri.path.delete_prefix('/')
    @calls << call
    @hooks[call]&.call(key)

    return error(403, 'AccessDenied') if refuse == call

    send(call, key, query, request)
  end

  private

  def name_of(method, query)
    case [method, *query.keys.sort]
    when [:get, 'object-lock'] then :lock_settings
    when [:post, 'uploads'] then :start
    when [:put, 'partNumber', 'uploadId'] then :part
    when [:post, 'uploadId'] then :complete
    when [:delete, 'uploadId'] then :abort
    else raise "the backup may not call #{method} #{query.keys}"
    end
  end

  def lock_settings(*)
    return error(404, 'ObjectLockConfigurationNotFoundError') if lock.nil?

    xml("<ObjectLockConfiguration>#{lock}</ObjectLockConfiguration>")
  end

  def start(key, *)
    id = "upload-#{@uploads.size + 1}"
    @uploads[id] = {}

    xml("<InitiateMultipartUploadResult><Key>#{key}</Key><UploadId>#{id}</UploadId></InitiateMultipartUploadResult>")
  end

  def part(_key, query, request)
    checksum = Digest::SHA256.base64digest(request.body)

    return error(400, 'BadDigest') if request.headers['X-Amz-Checksum-Sha256'] != checksum

    @part_sizes << request.body.bytesize
    @uploads.fetch(query['uploadId'])[query['partNumber'].to_i] = [request.body.b, checksum]

    { status: 200, headers: { 'ETag' => %("#{query['partNumber']}") } }
  end

  def complete(key, query, request)
    parts = @uploads.delete(query['uploadId'])
    listed = Nokogiri::XML(request.body).remove_namespaces!.xpath('//Part').to_h do |part|
      [part.at('PartNumber').text.to_i, part.at('ChecksumSHA256').text]
    end

    return error(400, 'InvalidPart') if listed != parts.transform_values(&:last)

    @objects[key] = parts.sort.map { |_, (body, _)| body }.join

    xml("<CompleteMultipartUploadResult><Key>#{key}</Key></CompleteMultipartUploadResult>")
  end

  def abort(key, query, *)
    @uploads.delete(query['uploadId'])
    @aborted << key

    { status: 204 }
  end

  def xml(body)
    { status: 200, headers: { 'Content-Type' => 'application/xml' }, body: }
  end

  def error(status, code)
    { status:, body: "<Error><Code>#{code}</Code><Message>example-secret example-bucket</Message></Error>" }
  end
end
