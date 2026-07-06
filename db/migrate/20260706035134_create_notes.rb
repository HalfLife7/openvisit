class CreateNotes < ActiveRecord::Migration[8.1]
  def change
    create_table :notes do |t|
      t.references :tenant, null: false, foreign_key: true
      t.string :content

      t.timestamps
    end
  end
end
