module CouchRest
  module Model
  
    # Thead safe caching of connection configuration files.
    class ConnectionConfig
      include Singleton

      def initialize
        @config_files = {}
        @mutex = Mutex.new
      end

      def [](file)
        @mutex.synchronize do
          @config_files[file] ||= load_config(file)
        end
      end

      private

      def load_config(file)
        if File.exist?(file)
          load_yaml(ERB.new(IO.read(file)).result).symbolize_keys
        else
          { }
        end
      end

      # Psych 4 (Ruby 3.1+) makes YAML.load a safe load without aliases, which
      # breaks configuration files that share settings through an alias
      # (<<: *default). Allow aliases, as YAML.load did before Psych 4.
      def load_yaml(content)
        if YAML.respond_to?(:unsafe_load)
          YAML.safe_load(content, aliases: true)
        else
          YAML.load(content)
        end
      end

    end

  end
end
