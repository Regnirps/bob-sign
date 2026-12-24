# frozen_string_literal: true

RSpec.describe BobBackup::Settings, :backup do
  let(:env) { backup_env }

  # The first is the example in age's own manual, the second was made with age 1.4.0 and its
  # private key was thrown away.
  let(:public_keys) do
    ['age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p',
     Rails.root.join('spec/fixtures/age_post_quantum_public_key.txt').read.strip]
  end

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

  it 'accepts both kinds of age public key' do
    public_keys.each { |key| expect(described_class.new(env.merge('BOB_BACKUP_RECIPIENT' => key))).to be_on }
  end

  it 'refuses a recipient that is not an age public key' do
    secret_key = File.readlines(BackupHelper::KEY_FILE).last.strip
    wrong = public_keys.flat_map do |key|
      [key.sub(/.\z/) { |char| char == 'q' ? 'p' : 'q' }, "#{key}q", key.chop, key.upcase, "#{key}\n-o"]
    end

    ['age1', 'ssh-ed25519 AAAA', secret_key, *wrong].each do |recipient|
      settings = described_class.new(env.merge('BOB_BACKUP_RECIPIENT' => recipient))

      expect([settings.on?, settings.invalid]).to eq([false, ['BOB_BACKUP_RECIPIENT']])
    end
  end

  it 'does not show a value when inspected' do
    expect(described_class.new(env).inspect).to eq('#<BobBackup::Settings>')
  end
end
