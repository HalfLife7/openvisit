# All encryption key material flows through this one seam (guide 8.2,
# plan §5). Phase 0: Rails encrypted credentials. Later: swap the body to
# fetch KMS envelope keys — call sites and the config below stay unchanged.
module KeySource
  def self.active_record_encryption
    keys = Rails.application.credentials.active_record_encryption
    return keys if keys.present?

    # CI runs without RAILS_MASTER_KEY on purpose — the master key lives in
    # dev and Kamal secrets, never GitHub. Fixed throwaway keys keep the
    # suite runnable keyless, in the test environment ONLY: anywhere else,
    # missing keys must stop boot, never run with known keys.
    unless Rails.env.test?
      raise "active_record_encryption keys missing from credentials — run bin/rails db:encryption:init and add them"
    end

    ActiveSupport::OrderedOptions.new.update(
      primary_key: "test-only-primary-key",
      deterministic_key: "test-only-deterministic-key",
      key_derivation_salt: "test-only-key-derivation-salt"
    )
  end
end

# SECRET_KEY_BASE_DUMMY marks the keyless Docker image build (assets:
# precompile runs without RAILS_MASTER_KEY by design — .dockerignore
# excludes config/master.key). No encryption keys can exist there and no
# encrypted data is touched, so skip configuration entirely. Runtime boot
# on the server never sets this variable and still fails closed above.
unless ENV["SECRET_KEY_BASE_DUMMY"]
  Rails.application.config.active_record.encryption.tap do |enc|
    keys = KeySource.active_record_encryption
    enc.primary_key         = keys.primary_key
    enc.deterministic_key   = keys.deterministic_key
    enc.key_derivation_salt = keys.key_derivation_salt
  end
end
