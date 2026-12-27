import Config

# scenic_mcp port. RUBEDO_MCP_PORT overrides it, for when another Scenic app
# on the machine already has this one.
config :scenic_mcp,
  port: String.to_integer(System.get_env("RUBEDO_MCP_PORT") || "9968"),
  app_name: "Rubedo"
