# frozen_string_literal: true

module BobBackup
  # The five settings. They have their own names, so they can't switch the app's own file
  # storage to S3. Off: none is there. On: all have a value and the recipient is an age
  # public key. Anything else is half set, and no copy is made.
  class Settings
    BUCKET = 'BOB_BACKUP_BUCKET'
    REGION = 'BOB_BACKUP_REGION'
    ACCESS_KEY_ID = 'BOB_BACKUP_ACCESS_KEY_ID'
    SECRET_ACCESS_KEY = 'BOB_BACKUP_SECRET_ACCESS_KEY'
    RECIPIENT = 'BOB_BACKUP_RECIPIENT'
    NAMES = [BUCKET, REGION, ACCESS_KEY_ID, SECRET_ACCESS_KEY, RECIPIENT].freeze

    BECH32_CHARS = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l'
    BECH32_GENERATOR = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3].freeze
    # The two kinds age-keygen makes: X25519 (up to age 1.3) and post-quantum (from age 1.4).
    RECIPIENT_REGEXP = /\A(?:(age)1([#{BECH32_CHARS}]{58})|(age1pq)1([#{BECH32_CHARS}]{1952}))\z/

    def initialize(env = ENV)
      @values = NAMES.index_with { |name| env[name]&.strip }
    end

    def bucket = @values[BUCKET]
    def region = @values[REGION]
    def access_key_id = @values[ACCESS_KEY_ID]
    def secret_access_key = @values[SECRET_ACCESS_KEY]
    def recipient = @values[RECIPIENT]

    def off?
      @values.values.all?(&:nil?)
    end

    def on?
      missing.empty? && invalid.empty?
    end

    def missing
      NAMES.select { |name| @values[name].blank? }
    end

    def invalid
      recipient.blank? || age_public_key?(recipient) ? [] : [RECIPIENT]
    end

    def inspect
      '#<BobBackup::Settings>'
    end

    private

    # An age public key is Bech32 text (BIP 173), whose last six characters are a check on
    # the rest, so a mistyped key is caught here and not by a failed copy.
    def age_public_key?(text)
      kind, data = RECIPIENT_REGEXP.match(text)&.captures&.compact

      return false unless kind

      values = kind.bytes.map { |byte| byte >> 5 } + [0] + kind.bytes.map { |byte| byte & 31 } +
               data.chars.map { |char| BECH32_CHARS.index(char) }

      values.reduce(1) { |sum, value| bech32_step(sum, value) } == 1
    end

    def bech32_step(sum, value)
      top = sum >> 25
      sum = ((sum & 0x1ffffff) << 5) ^ value

      BECH32_GENERATOR.each_with_index.reduce(sum) do |result, (number, bit)|
        (top >> bit).allbits?(1) ? result ^ number : result
      end
    end
  end
end
