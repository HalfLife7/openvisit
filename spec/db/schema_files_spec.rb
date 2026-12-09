require "rails_helper"

# On a database with no tables, db:prepare loads the schema file at this path,
# in the format that database's config names. If the file is missing it loads
# nothing, silently, and the app dies at boot on its first query (Solid Queue:
# relation "solid_queue_recurring_tasks" does not exist). So every database in
# every environment, the deployed ones included, needs its file.
RSpec.describe "Schema files" do
  # database.yml's `default:` anchor parses as an environment too; it isn't one.
  def self.db_configs
    ActiveRecord::Base.configurations.configurations
      .select(&:database_tasks?).reject { |db_config| db_config.env_name == "default" }
  end

  def schema_path(db_config)
    Pathname(ActiveRecord::Tasks::DatabaseTasks.schema_dump_path(db_config)).relative_path_from(Rails.root)
  end

  db_configs.each do |db_config|
    it "has the file db:prepare loads for #{db_config.env_name} #{db_config.name}" do
      expect(Rails.root.join(schema_path(db_config))).to exist
    end
  end

  # schema.rb cannot represent RLS policies: a primary database rebuilt from it
  # would come up with no row-level security at all.
  it "keeps every primary database in structure.sql" do
    primaries = self.class.db_configs.select { |db_config| db_config.name == "primary" }

    expect(primaries.map { |db_config| schema_path(db_config).to_s }.uniq).to eq([ "db/structure.sql" ])
  end
end
