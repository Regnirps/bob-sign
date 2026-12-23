# frozen_string_literal: true

# BOB Pro (SEC-4): the states of a browser sign-in, in one place. Included in User.
#
# - SIGNED_OUT: nobody is signed in. A sign-in that is over reads as this too, because
#   serialize_from_session and serialize_from_cookie below stop returning the user.
# - SETUP_REQUIRED: signed in, but the account forces 2FA and this person has no code yet
#   (User#mfa_setup_required?). Only the 2FA setup page and the Devise pages may be used.
# - ACTIVE: signed in, nothing missing.
#
# A sign-in starts when the password (and code) are accepted and ends max_age later. The
# start is kept in the session and in the remember cookie, and coming back on either one
# never moves it.
module SignInSession
  extend ActiveSupport::Concern

  SIGNED_OUT = :signed_out
  SETUP_REQUIRED = :setup_required
  ACTIVE = :active

  MAX_DAYS = 14
  SEPARATOR = ':'

  def self.state(user)
    return SIGNED_OUT if user.nil?

    user.mfa_setup_required? ? SETUP_REQUIRED : ACTIVE
  end

  # For code that serves signed-out people too: the user when the sign-in is ACTIVE, else nil.
  def self.active_user(user)
    user if state(user) == ACTIVE
  end

  # SESSION_REMEMBER_DAYS can only shorten the period; anything but 1 to 14 means 14.
  def self.max_age
    days = ENV['SESSION_REMEMBER_DAYS'].to_i

    (days.between?(1, MAX_DAYS) ? days : MAX_DAYS).days
  end

  included do
    # Set only on a user loaded from a session or a remember cookie; nil means that the
    # password has just been entered, so the sign-in starts now.
    attr_accessor :signed_in_at
  end

  def remember_expires_at
    (signed_in_at || Time.current) + self.class.remember_for
  end

  class_methods do
    def remember_for
      SignInSession.max_age
    end

    # The start shares the salt's slot, so that an image without this change reads the
    # session as signed out instead of failing on an extra value.
    def serialize_into_session(record)
      key, salt = super

      [key, [salt, sign_in_start(record)].join(SEPARATOR)]
    end

    def serialize_from_session(key, salt_and_start)
      salt, separator, start = salt_and_start.to_s.rpartition(SEPARATOR)

      return if separator.empty?

      signed_in_at = Time.zone.at(start.to_f)

      return if signed_in_at <= remember_for.ago

      super(key, salt)&.tap { |record| record.signed_in_at = signed_in_at }
    end

    def serialize_into_cookie(record)
      key, token, = super

      [key, token, sign_in_start(record)]
    end

    # Devise refuses a cookie older than remember_for (Rememberable#remember_me?).
    def serialize_from_cookie(key, token, start)
      super&.tap { |record| record.signed_in_at = Time.zone.at(start.to_f) }
    end

    private

    def sign_in_start(record)
      (record.signed_in_at || Time.now.utc).to_f.to_s
    end
  end
end
