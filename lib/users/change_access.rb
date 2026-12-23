# frozen_string_literal: true

module Users
  # BOB Pro: saves a change to a person's role, archived state or account. An account always keeps an active Admin, and
  # someone who stops being an active Admin of an account loses what they could know of its test mode.
  module ChangeAccess
    LastAdmin = Class.new(StandardError)

    module_function

    # False when the user is not valid; raises LastAdmin, with nothing saved, when no active Admin would be left.
    # Archiving or restoring alone skips the other checks, so an old row that no longer passes them can still go.
    def save(user)
      ApplicationRecord.transaction do
        # Two changes at once wait for each other here, so the second one sees the first one's result.
        Account.where(id: [user.account_id_in_database, user.account_id].compact).order(:id).lock.pluck(:id)

        admin_of = User.active_admins.where(id: user.id).pick(:account_id)

        next false unless user.save(validate: user.changed != ['archived_at'])

        ended(admin_of) if admin_of && !(user.active_admin? && user.account_id == admin_of)

        true
      end
    end

    def ended(account_id)
      raise LastAdmin unless User.active_admins.exists?(account_id:)

      replace_testing_credentials(account_id)
    end

    def replace_testing_credentials(account_id)
      testing_accounts = AccountLinkedAccount.testing.where(account_id:).select(:linked_account_id)

      User.where(account_id: testing_accounts).find_each do |testing_user|
        testing_user.access_tokens.destroy_all
        testing_user.mcp_tokens.destroy_all
        # Not held up by an email the app would no longer accept: the password has to go.
        testing_user.password = SecureRandom.hex
        testing_user.save!(validate: false)
      end
    end
  end
end
