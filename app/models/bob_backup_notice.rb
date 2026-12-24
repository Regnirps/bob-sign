# frozen_string_literal: true

# BOB Pro addition (SIGN-BAK-1): one row per backup email, saved before the email is sent.
# The unique key is what stops a restart, or a second process, from sending it again.
class BobBackupNotice < ApplicationRecord
  # True for the one caller that may send this notice.
  def self.claim(kind, key)
    insert({ kind:, key: "#{kind}:#{key}", created_at: Time.current }, unique_by: :key).rows.any?
  end
end
