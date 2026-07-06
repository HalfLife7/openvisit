class ConvertTimestampsToTimestamptz < ActiveRecord::Migration[8.1]
  # Existing values were written by ActiveRecord, which stores UTC, so the
  # wall-clock readings are reinterpreted as UTC instants (and back, on down).
  TABLES = %i[tenants notes].freeze

  def up
    TABLES.each do |table|
      %i[created_at updated_at].each do |column|
        # String type: the PG adapter drops :precision when changing to
        # :timestamptz, and bare timestamptz would dump as `precision: nil`.
        change_column table, column, "timestamptz(6)", null: false,
          using: "#{column} AT TIME ZONE 'UTC'"
      end
    end
  end

  def down
    TABLES.each do |table|
      %i[created_at updated_at].each do |column|
        change_column table, column, "timestamp(6)", null: false,
          using: "#{column} AT TIME ZONE 'UTC'"
      end
    end
  end
end
