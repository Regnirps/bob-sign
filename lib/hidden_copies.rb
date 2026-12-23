# frozen_string_literal: true

# BOB Pro: the hidden-copy (BCC) addresses that get the signed documents, from the sender, the template or the account.
# The one place that decides which of them are used.
module HiddenCopies
  TEMPLATE_KEY = 'bcc_completed'

  module_function

  # Who gets a hidden copy of this submission. Decided when the emails go out, not when it was sent for signing.
  # What the sender typed always counts. On the pages the default goes out as well; an API request replaces it.
  def for_submission(submission)
    typed = parse(submission.preferences[TEMPLATE_KEY])

    return unique(typed) if typed.present? && !submission.source_invite?

    unique(typed + default_for(submission))
  end

  # The template's address, or the account's when the template has none or all of its are skipped.
  def default_for(submission)
    owner = submission.owner

    allowed = template_addresses_used?(submission.template, owner) ? parse_template(submission.template) : []
    allowed -= not_allowed(submission.account_id, allowed, owner:)

    return allowed if allowed.present?

    addresses = parse(account_config(submission.account_id)&.value)

    addresses - not_allowed(submission.account_id, addresses, owner:)
  end

  # The addresses among these that belong to someone in the account who is neither an active Admin nor the owner.
  def not_allowed(account_id, addresses, owner: nil)
    return [] if addresses.blank?

    users = User.where(account_id:).where(User.arel_table[:email].lower.in(addresses.map(&:downcase)))
    emails = users.reject { |user| user.active_admin? || user.id == owner&.id }.to_set { |user| user.email.downcase }

    addresses.select { |address| emails.include?(address.downcase) }
  end

  # Templates of the account, and the account itself, that send hidden copies to this address.
  def using(account, email)
    templates = account.templates.where('preferences LIKE ?', "%#{TEMPLATE_KEY}%")
                       .order(:id).select { |template| includes?(parse_template(template), email) }
    config = account_config(account.id)

    [templates, (config if includes?(parse(config&.value), email))]
  end

  # Whether a login email that was just changed is still a hidden-copy address somewhere in the account.
  def left_behind?(user)
    user.saved_change_to_email? && using(user.account, user.email_previously_was).flatten.compact.any?
  end

  # Takes one address out of every template of the account and out of the account's own setting.
  def clear(account, email)
    templates, config = using(account, email)

    ApplicationRecord.transaction do
      templates.each do |template|
        # The lock reads the template again, so an address or a setting saved in the meantime is kept.
        template.with_lock do
          assign_template(template, parse_template(template).reject { |address| same?(address, email) }).save!
        end
      end

      next unless config

      addresses = parse(config.value).reject { |e| same?(e, email) }

      addresses.present? ? config.update!(value: addresses.join(', ')) : config.destroy!
    end
  end

  def assign_template(template, addresses)
    template.preferences = template.preferences.except(TEMPLATE_KEY)
    template.preferences[TEMPLATE_KEY] = addresses.join(', ') if addresses.present?

    template
  end

  def parse_template(template)
    parse(template&.preferences&.dig(TEMPLATE_KEY))
  end

  def parse(value)
    value.to_s.scan(User::EMAIL_REGEXP)
  end

  def template_addresses_used?(template, owner)
    return false unless template

    template.shared_with_team? || template.author.active_admin? || template.author_id == owner&.id
  end

  def account_config(account_id)
    AccountConfig.find_by(account_id:, key: AccountConfig::BCC_EMAILS)
  end

  def unique(addresses)
    addresses.uniq(&:downcase)
  end

  def includes?(addresses, email)
    addresses.any? { |address| same?(address, email) }
  end

  def same?(address, email)
    address.casecmp?(email.to_s)
  end
end
