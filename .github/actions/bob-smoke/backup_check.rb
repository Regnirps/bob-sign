# frozen_string_literal: true

# Smoke test, step 2 (run by smoke.sh inside the image, without the app's code): opens a copy
# with the private key, restores the database into a new empty one and compares everything
# with the original. Any difference, or a copy that can't be opened, ends with an error.
# Arguments: copy folder, key file, folder of the original files. Env: DATABASE_URL.
require 'digest'
require 'json'
require 'open3'
require 'tmpdir'

COPY, KEY, ORIGINAL_FILES = ARGV
ORIGINAL = ENV.fetch('DATABASE_URL')
NAME = "restored_#{Process.pid}".freeze
RESTORED = ORIGINAL.sub(%r{/[^/]+\z}, "/#{NAME}")

def run(what, *command)
  output, status = Open3.capture2(*command)

  abort("CHECK FAILED: #{what}") unless status.success?

  output
end

def query(database, sql)
  run('query', 'psql', '--no-psqlrc', '--tuples-only', '--no-align', '--field-separator=|', '--set=ON_ERROR_STOP=1',
      '--command', sql, database).lines(chomp: true)
end

def same!(what, one, other)
  abort("CHECK FAILED: #{what} differ") unless one == other
end

def sha256(path)
  Digest::SHA256.file(path).hexdigest
end

def row_counts(database, tables)
  tables.zip(tables.map { |name| query(database, "SELECT count(*) FROM #{name}").first.to_i }).to_h
end

def compare_tables(manifest)
  list = "SELECT schemaname || '.' || tablename FROM pg_tables " \
         "WHERE schemaname NOT IN ('pg_catalog', 'information_schema') ORDER BY 1"
  tables = query(ORIGINAL, list)

  abort('CHECK FAILED: no tables') if tables.size < 20

  same!('table names', tables, query(RESTORED, list))

  counts = row_counts(ORIGINAL, tables)

  same!('row counts', counts, row_counts(RESTORED, tables))
  same!('row counts in the manifest', counts, manifest.dig('database', 'rows'))

  puts "#{tables.size} tables with #{counts.values.sum} rows are the same"
end

def compare_files(manifest, folder)
  missing = []
  damaged = []
  rows = query(RESTORED, 'SELECT id, key, checksum FROM active_storage_blobs ORDER BY id')

  abort('CHECK FAILED: no files') if rows.empty?

  rows.each do |row|
    id, key, checksum = row.split('|')
    path = "#{key[0, 2]}/#{key[2, 2]}/#{key}"

    next missing << id.to_i unless File.exist?("#{folder}/#{path}")

    same!("contents of file #{id}", sha256("#{ORIGINAL_FILES}/#{path}"), sha256("#{folder}/#{path}"))
    damaged << id.to_i if Digest::MD5.file("#{folder}/#{path}").base64digest != checksum
  end

  same!('missing files', missing, manifest.dig('files', 'missing_ids'))
  same!('damaged files', damaged, manifest.dig('files', 'damaged_ids'))
  same!('file counts', rows.size - missing.size, manifest.dig('files', 'count'))

  puts "#{rows.size} files are the same (#{missing.size} missing and #{damaged.size} damaged, as the manifest says)"
end

Dir.mktmpdir do |work|
  %w[manifest.json database.dump files.tar].each do |name|
    run("#{name}.age cannot be opened", 'age', '--decrypt', '-i', KEY, '-o', "#{work}/#{name}", "#{COPY}/#{name}.age")
  end

  manifest = JSON.parse(File.read("#{work}/manifest.json"))
  query(ORIGINAL, "CREATE DATABASE #{NAME}")

  begin
    run('pg_restore', 'pg_restore', '--exit-on-error', '--no-owner', '--dbname', RESTORED, "#{work}/database.dump")
    compare_tables(manifest)

    Dir.mkdir("#{work}/files")
    run('files.tar cannot be unpacked', 'tar', '-xf', "#{work}/files.tar", '-C', "#{work}/files")
    compare_files(manifest, "#{work}/files")
  ensure
    query(ORIGINAL, "DROP DATABASE #{NAME}")
  end

  puts 'Copy OK'
end
