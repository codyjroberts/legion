import Config

# Everything Legion needs is decided when it starts: see runtime.exs.
config :logger, level: :warning
config :phoenix, :json_library, Jason
