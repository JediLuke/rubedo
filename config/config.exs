import Config

config :scenic, :assets, module: Rubedo.Assets

config :logger, level: :info

import_config "#{Mix.env()}.exs"
