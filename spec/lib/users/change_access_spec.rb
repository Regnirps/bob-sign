# frozen_string_literal: true

# Two real connections, so the lock is the database's own. Nothing here rolls back, so it cleans up after itself.
describe Users::ChangeAccess do
  self.use_transactional_tests = false

  let(:account) { create(:account) }
  let(:admins) { create_list(:user, 2, account:) }

  after do
    User.where(account:).find_each(&:destroy!)
    account.destroy!
  end

  def wait_until
    100.times do
      return true if yield

      sleep 0.05
    end

    false
  end

  def waiting_for_a_lock?
    ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock'"
    ).positive?
  end

  def demote(id)
    ActiveRecord::Base.connection_pool.with_connection do
      user = User.find(id)
      user.role = User::MEMBER_ROLE
      described_class.save(user)
      :demoted
    rescue described_class::LastAdmin
      :refused
    end
  end

  it 'refuses one of two Admins who demote each other at the same moment' do
    first, second = admins
    in_the_middle = Queue.new
    go_on = Queue.new

    # The first change has the lock and has saved, but its transaction is still open.
    allow(described_class).to receive(:ended).and_wrap_original do |original, *args|
      if Thread.current[:goes_first]
        in_the_middle << true
        go_on.pop
      end

      original.call(*args)
    end

    first_change = Thread.new do
      Thread.current[:goes_first] = true
      demote(first.id)
    end
    in_the_middle.pop

    second_change = Thread.new { demote(second.id) }
    waited = wait_until { waiting_for_a_lock? }
    go_on << true

    expect([first_change.value, second_change.value]).to eq(%i[demoted refused])
    expect(waited).to be(true)
    expect([first.reload.role, second.reload.role]).to eq(%w[member admin])
  end
end
