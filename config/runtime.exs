import Config

# Where the Gleam compiler is, when it is not on the PATH.
if gleam = System.get_env("RUBEDO_GLEAM") do
  config :rubedo, gleam: gleam
end

# As a Model Context Protocol server, standard output carries the protocol:
# the log goes to standard error, and there is no window unless one is asked for.
if System.get_env("RUBEDO_MCP") do
  config :logger, :default_handler, config: [type: :standard_error]
  config :rubedo, window: System.get_env("RUBEDO_WINDOW") == "1"

  if project = System.get_env("RUBEDO_PROJECT") do
    config :rubedo, project: project
  end
end
