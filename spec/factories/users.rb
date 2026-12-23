# frozen_string_literal: true

FactoryBot.define do
  factory :user do
    account
    first_name { Faker::Name.first_name }
    last_name { Faker::Name.last_name }
    password { 'strong_password' }
    role { User::ADMIN_ROLE }
    email { Faker::Internet.email }

    trait :member do
      role { User::MEMBER_ROLE }
    end
  end
end
