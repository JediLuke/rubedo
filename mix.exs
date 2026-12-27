defmodule Rubedo.MixProject do
  use Mix.Project

  def project do
    [
      app: :rubedo,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      compilers: [:boundary] ++ Mix.compilers() ++ spex_compilers(),
      spex: [pattern: "test/spex/**/*_spex.exs", boundary: Rubedo.Spex],
      # `mix test` warns about files under test/ that it will not run. Spex are
      # run by `mix spex`, and test/support is compiled, not collected.
      test_ignore_filters: [~r/_spex\.exs$/, ~r/test\/support\//],
      aliases: aliases(),
      deps: deps()
    ]
  end

  def cli do
    [preferred_envs: [spex: :test, precommit: :test]]
  end

  defp aliases do
    [
      precommit: [&strict_compile/1, "format --check-formatted", "test"]
    ]
  end

  # Compile everything from scratch and refuse any warning. That includes
  # boundary violations, which `--warnings-as-errors` lets through: a core
  # module that reaches for a process or for Scenic, or a spex that reaches
  # inside the tool.
  defp strict_compile(_args) do
    case Mix.Task.run("compile", ["--force", "--all-warnings", "--return-errors"]) do
      {:error, _diagnostics} ->
        Mix.raise("Compilation failed")

      {_status, diagnostics} ->
        case Enum.filter(diagnostics, &(&1.severity in [:warning, :error])) do
          [] ->
            :ok

          found ->
            for diagnostic <- found do
              Mix.shell().error(
                "#{diagnostic.file}:#{inspect(diagnostic.position)}: #{diagnostic.message}"
              )
            end

            Mix.raise(
              "#{length(found)} warning(s). Boundary violations count: fix them, do not widen the boundary."
            )
        end
    end
  end

  # Mix.Tasks.Compile.Spex ships with sexy_spex, a dev/test-only dependency.
  defp spex_compilers do
    if Mix.env() in [:dev, :test], do: [:spex], else: []
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  def application do
    [
      mod: {Rubedo.Application, []},
      # :compiler is what turns a node's source into a loaded module at run time
      extra_applications: [:logger, :crypto, :compiler]
    ]
  end

  defp deps do
    [
      fork(
        :scenic,
        "../flx/scenic",
        "https://github.com/Jediluke/scenic.git",
        "731293499f98ae4364db796468fb8a4ecbd714a2",
        override: true
      ),
      fork(
        :scenic_driver_local,
        "../flx/scenic_driver_local",
        "https://github.com/JediLuke/scenic_driver_local.git",
        "97d241c464ef7aee7a749a839b3e2df63cdf6a82",
        override: true
      ),
      {:font_metrics, "~> 0.5"},
      {:truetype_metrics, "~> 0.6"},
      {:nimble_options, "~> 1.0", override: true},
      {:elixir_make, "~> 0.6", override: true},
      {:jason, "~> 1.4"},
      # Lisp Flavoured Erlang, for boxes written in it
      {:lfe, "~> 2.2"},
      # 0.10.4 is the version sexy_spex's compiler knows how to ask about spex
      # modules; with a newer one the spex boundary silently checks nothing.
      {:boundary, "0.10.4", runtime: false},

      # dev and test tools
      fork(
        :sexy_spex,
        "../flx/spex",
        "https://github.com/JediLuke/spex.git",
        "a668c2302e9f37257050982e6f74be3bb8e1c25c",
        only: [:test, :dev],
        override: true
      ),
      fork(
        :scenic_mcp,
        "../flx/scenic_mcp_experimental",
        "https://github.com/scenic-contrib/scenic_mcp_experimental.git",
        "8ebf0c6a3709fba0beae9a05d4454c60c5acee09",
        only: [:dev, :test],
        # started by Rubedo.Application, which carries on when its port is taken
        runtime: false,
        override: true
      ),
      {:stream_data, "~> 1.4", only: [:test, :dev]}
    ]
  end

  # Pinned git revisions are the default, so cloning Rubedo on its own is
  # enough to build it. RUBEDO_LOCAL_DEPS=1 switches to the sibling checkouts
  # (../flx/scenic and friends) for work that spans this repo and a fork.
  defp fork(name, path, git, ref, opts) do
    source =
      if System.get_env("RUBEDO_LOCAL_DEPS") in ["1", "true"] do
        [path: path]
      else
        [git: git, ref: ref]
      end

    {name, Keyword.merge(source, opts)}
  end
end
