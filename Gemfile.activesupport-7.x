source "https://rubygems.org"
gemspec

gem 'activesupport', '~> 7.0'
# couchrest 2.0.1 (via multi_json) is not compatible with json 3.x
gem 'json', '< 3'
