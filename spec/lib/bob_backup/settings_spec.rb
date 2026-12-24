# frozen_string_literal: true

RSpec.describe BobBackup::Settings, :backup do
  let(:env) { backup_env }

  it 'is off when none of the five settings is there' do
    settings = described_class.new({ 'AWS_ACCESS_KEY_ID' => 'example' })

    expect([settings.off?, settings.on?]).to eq([true, false])
  end

  it 'is on when all five have a value and the recipient is an age public key' do
    settings = described_class.new(env.transform_values { |value| " #{value}\n" })

    expect([settings.off?, settings.on?]).to eq([false, true])
    expect(settings.recipient).to eq(env['BOB_BACKUP_RECIPIENT'])
  end

  it 'is neither when any one is missing or blank, and names it' do
    described_class::NAMES.each do |name|
      [env.except(name), env.merge(name => ' ')].each do |values|
        settings = described_class.new(values)

        expect([settings.off?, settings.on?, settings.missing, settings.invalid]).to eq([false, false, [name], []])
      end
    end
  end

  it 'refuses a recipient that is not an age public key' do
    key = env['BOB_BACKUP_RECIPIENT']
    typo = key.sub(/.\z/) { |char| char == 'q' ? 'p' : 'q' }
    secret_key = File.readlines(BackupHelper::KEY_FILE).last.strip

    ['age1', typo, "#{key}q", key.upcase, "#{key}\n-o", 'ssh-ed25519 AAAA', secret_key].each do |recipient|
      settings = described_class.new(env.merge('BOB_BACKUP_RECIPIENT' => recipient))

      expect([settings.on?, settings.invalid]).to eq([false, ['BOB_BACKUP_RECIPIENT']])
    end
  end

  it 'does not show a value when inspected' do
    expect(described_class.new(env).inspect).to eq('#<BobBackup::Settings>')
  end
end
