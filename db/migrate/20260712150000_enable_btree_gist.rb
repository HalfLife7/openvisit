class EnableBtreeGist < ActiveRecord::Migration[8.1]
  # gist equality on scalar columns (resource_id WITH =) — required by the
  # reservations exclusion constraint. Owner-only DDL; bin/migrate runs it.
  def change
    enable_extension "btree_gist"
  end
end
