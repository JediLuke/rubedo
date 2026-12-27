import Config

config :logger, level: :warning

# Unit tests never open a window. Spex start one themselves through
# Rubedo.TestHelpers.Window.
config :rubedo, window: false

config :scenic_mcp,
  port: String.to_integer(System.get_env("RUBEDO_MCP_TEST_PORT") || "9958"),
  app_name: "Rubedo"

config :sexy_spex, quiet: false
