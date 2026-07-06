# All timestamps are timestamptz (project convention). Rails' default
# :datetime maps to `timestamp without time zone`, which carries no signal
# that values are UTC once anything reads the database without ActiveRecord
# (raw SQL, reporting, psql). This makes every :datetime column timestamptz.
ActiveSupport.on_load(:active_record_postgresqladapter) do
  self.datetime_type = :timestamptz
end
