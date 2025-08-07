require 'zstd-ruby'
require 'base64'
require 'sidekiq-compress/version'
require 'sidekiq-compress/client_middleware'
require 'sidekiq-compress/server_middleware'
require 'sidekiq-compress/worker'

module Sidekiq::Compress
  class InvalidParameterError < StandardError; end
end
