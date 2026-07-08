# Scratch deterministic-encryption field (guide 8.2): proves queryable
# encryption end-to-end before a real field needs it (patients.email,
# Phase 1). Notes is already tenant-scoped; this is a plain column add.
class AddLookupEmailToNotes < ActiveRecord::Migration[8.1]
  def change
    add_column :notes, :lookup_email, :string
  end
end
