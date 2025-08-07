require "test_helper"

class Sidekiq::CompressTest < Minitest::Test
  def test_that_it_has_a_version_number
    refute_nil ::Sidekiq::Compress::VERSION
  end

  def test_compress_params_compress_all_strings
    params = ["hello", "world", 123, nil]
    result = Sidekiq::Compress::CompressParams.call(params)
    
    assert_equal 4, result.length
    assert result[0] != "hello"
    assert result[1] != "world"
    assert_equal 123, result[2]
    assert_nil result[3]
    
    # Verify strings can be decompressed
    decompressed_0 = Zstd.decompress(Base64.decode64(result[0])).force_encoding('UTF-8')
    decompressed_1 = Zstd.decompress(Base64.decode64(result[1])).force_encoding('UTF-8')
    assert_equal "hello", decompressed_0
    assert_equal "world", decompressed_1
  end

  def test_compress_params_compress_by_index
    params = ["hello", "world", "test"]
    compress_indexes = [0, 2]
    result = Sidekiq::Compress::CompressParams.call(params, compress_indexes)
    
    assert_equal 3, result.length
    assert result[0] != "hello"
    assert_equal "world", result[1]
    assert result[2] != "test"
    
    # Verify compressed strings can be decompressed
    decompressed_0 = Zstd.decompress(Base64.decode64(result[0])).force_encoding('UTF-8')
    decompressed_2 = Zstd.decompress(Base64.decode64(result[2])).force_encoding('UTF-8')
    assert_equal "hello", decompressed_0
    assert_equal "test", decompressed_2
  end

  def test_compress_params_raises_error_for_non_string_at_index
    params = ["hello", 123, "test"]
    compress_indexes = [1]
    
    error = assert_raises Sidekiq::Compress::InvalidParameterError do
      Sidekiq::Compress::CompressParams.call(params, compress_indexes)
    end
    
    assert_equal "Parameter at index 1 must be a string!", error.message
  end

  def test_decompress_params_decompress_all
    # First compress some data
    original_params = ["hello", "world", 123, nil]
    compressed_params = ["hello", "world", 123, nil].map do |param|
      param.class == String ? Base64.encode64(Zstd.compress(param)) : param
    end
    
    result = Sidekiq::Compress::DecompressParams.call(compressed_params)
    
    assert_equal original_params, result
  end

  def test_decompress_params_decompress_by_index
    # Prepare mixed data with some compressed strings
    compressed_hello = Base64.encode64(Zstd.compress("hello"))
    compressed_test = Base64.encode64(Zstd.compress("test"))
    params = [compressed_hello, "world", compressed_test]
    decompress_indexes = [0, 2]
    
    result = Sidekiq::Compress::DecompressParams.call(params, decompress_indexes)
    
    assert_equal ["hello", "world", "test"], result
  end

  def test_worker_mixin_adds_compress_params_method
    test_class = Class.new do
      include Sidekiq::Compress::Worker
    end
    
    assert test_class.respond_to?(:compress_params)
    
    test_class.compress_params(index: [0, 1])
    assert_equal [{index: [0, 1]}], test_class.sidekiq_compress_params
  end

  def test_client_middleware_skips_non_compress_workers
    middleware = Sidekiq::Compress::ClientMiddleware.new
    
    # Mock a regular worker class
    regular_worker = Class.new
    msg = {"class" => regular_worker, "args" => ["test"]}
    
    called = false
    middleware.call(regular_worker, msg, "default", nil) { called = true }
    
    assert called
    assert_equal ["test"], msg["args"]
  end

  def test_client_middleware_compresses_compress_worker_params
    middleware = Sidekiq::Compress::ClientMiddleware.new
    
    # Mock a compress worker class
    compress_worker = Class.new do
      include Sidekiq::Compress::Worker
      compress_params(index: [0])
    end
    
    original_args = ["hello world"]
    msg = {"class" => compress_worker, "args" => original_args.dup}
    
    called = false
    middleware.call(compress_worker, msg, "default", nil) { called = true }
    
    assert called
    refute_equal original_args, msg["args"]
    
    # Verify the first arg was compressed
    decompressed = Zstd.decompress(Base64.decode64(msg["args"][0])).force_encoding('UTF-8')
    assert_equal "hello world", decompressed
  end

  def test_server_middleware_skips_non_compress_workers
    middleware = Sidekiq::Compress::ServerMiddleware.new
    
    # Mock a regular worker class
    regular_worker = Class.new
    msg = {"class" => regular_worker, "args" => ["test"]}
    
    called = false
    middleware.call(regular_worker, msg, "default") { called = true }
    
    assert called
    assert_equal ["test"], msg["args"]
  end

  def test_server_middleware_decompresses_compress_worker_params
    middleware = Sidekiq::Compress::ServerMiddleware.new
    
    # Mock a compress worker class
    compress_worker = Class.new do
      include Sidekiq::Compress::Worker
      compress_params(index: [0])
    end
    
    # Prepare compressed data
    compressed_param = Base64.encode64(Zstd.compress("hello world"))
    msg = {"class" => compress_worker, "args" => [compressed_param]}
    
    called = false
    middleware.call(compress_worker, msg, "default") { called = true }
    
    assert called
    assert_equal ["hello world"], msg["args"]
  end

  def test_configure_client_middleware
    mock_chain = []
    mock_config = Object.new
    
    mock_config.define_singleton_method(:client_middleware) do |&block|
      block.call(self)
    end
    
    mock_config.define_singleton_method(:add) do |middleware_class|
      mock_chain << middleware_class
    end
    
    Sidekiq::Compress.configure_client_middleware(mock_config)
    
    assert_includes mock_chain, Sidekiq::Compress::ClientMiddleware
  end

  def test_configure_server_middleware
    mock_chain = []
    mock_config = Object.new
    
    mock_config.define_singleton_method(:server_middleware) do |&block|
      block.call(self)
    end
    
    mock_config.define_singleton_method(:add) do |middleware_class|
      mock_chain << middleware_class
    end
    
    Sidekiq::Compress.configure_server_middleware(mock_config)
    
    assert_includes mock_chain, Sidekiq::Compress::ServerMiddleware
  end

  def test_end_to_end_compression_decompression
    # Test the full cycle with a compress worker
    compress_worker = Class.new do
      include Sidekiq::Compress::Worker
      compress_params(index: [0, 2])
    end
    
    # Original message
    original_args = ["large text data", 42, "another large text", nil]
    msg = {"class" => compress_worker, "args" => original_args.dup}
    
    # Client middleware compresses
    client_middleware = Sidekiq::Compress::ClientMiddleware.new
    client_middleware.call(compress_worker, msg, "default", nil) {}
    
    # Verify compression happened
    refute_equal original_args[0], msg["args"][0]
    assert_equal 42, msg["args"][1]
    refute_equal original_args[2], msg["args"][2]
    assert_nil msg["args"][3]
    
    # Server middleware decompresses
    server_middleware = Sidekiq::Compress::ServerMiddleware.new
    server_middleware.call(compress_worker, msg, "default") {}
    
    # Verify decompression restored original data
    assert_equal original_args, msg["args"]
  end
end
