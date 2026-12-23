# frozen_string_literal: true

class Ability
  include CanCan::Ability

  # BOB Pro: full access only when the role is exactly Admin. A role this file does not know keeps its own profile
  # and 2FA setup and nothing else.
  def initialize(user)
    case user.role
    when User::ADMIN_ROLE then admin_rules(user)
    when User::MEMBER_ROLE then member_rules(user)
    else can(:manage, User, id: user.id)
    end
  end

  private

  def admin_rules(user)
    can %i[read create update clone], Template, Abilities::TemplateConditions.collection(user) do |template|
      Abilities::TemplateConditions.entity(template, user:, ability: 'manage')
    end

    can %i[archive destroy share_with_team set_hidden_copy], Template, account_id: user.account_id
    can :manage, TemplateFolder, account_id: user.account_id
    can :manage, TemplateSharing, template: { account_id: user.account_id }
    can :manage, Submission, account_id: user.account_id
    can :manage, Submitter, account_id: user.account_id
    can :manage, User, account_id: user.account_id
    can :manage, EncryptedConfig, account_id: user.account_id
    can :manage, EncryptedUserConfig, user_id: user.id
    can :manage, AccountConfig, account_id: user.account_id
    can :manage, UserConfig, user_id: user.id
    can :manage, Account, id: user.account_id
    can :manage, AccessToken, user_id: user.id
    can :manage, McpToken, user_id: user.id
    can :manage, WebhookUrl, account_id: user.account_id

    can :manage, :mcp
  end

  # No rule here gives :destroy or :manage on a document or template: archiving is its own permission, and deleting
  # for good is for Admins only.
  def member_rules(user)
    member_template_rules(user)

    can %i[read create update archive], Submission, Submissions::Owner.scope(user) do |submission|
      Abilities::MemberConditions.owned_submission?(submission, user)
    end

    can %i[read create update], Submitter, Abilities::MemberConditions.owned_submitters(user) do |submitter|
      Abilities::MemberConditions.owned_submission?(submitter.submission, user)
    end

    can :manage, User, id: user.id
    can :manage, EncryptedUserConfig, user_id: user.id
    can :manage, UserConfig, user_id: user.id
    can :manage, AccessToken, user_id: user.id
    can :manage, McpToken, user_id: user.id

    can :manage, :mcp
  end

  def member_template_rules(user)
    can %i[read clone], Template, Abilities::MemberConditions.readable_templates(user) do |template|
      Abilities::MemberConditions.readable_template?(template, user)
    end

    can :create, Template, Abilities::MemberConditions.editable_templates(user) do |template|
      Abilities::MemberConditions.creatable_template?(template, user)
    end

    can %i[update archive], Template, Abilities::MemberConditions.editable_templates(user) do |template|
      Abilities::MemberConditions.editable_template?(template, user)
    end

    can :read, TemplateFolder, Abilities::MemberConditions.visible_folders(user) do |folder|
      Abilities::MemberConditions.visible_folders(user).exists?(id: folder.id)
    end
  end
end
