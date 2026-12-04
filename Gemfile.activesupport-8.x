source "https://rubygems.org"
gemspec

# ActiveSupport 8 requires Ruby >= 3.2
gem 'activesupport', '~> 8.0'
# couchrest 2.0.1 (via multi_json) is not compatible with json 3.x
gem 'json', '< 3'
