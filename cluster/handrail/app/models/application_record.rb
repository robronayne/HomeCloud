# The tables are in cluster/postgres/databases/handrail. Use them through Database.try, because this
# app has to work without them
class ApplicationRecord < ActiveRecord::Base
  primary_abstract_class
end
