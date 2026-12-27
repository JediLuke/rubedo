defmodule Rubedo.Kinds.Fused do
  @moduledoc """
  A run of pure boxes as one box. See `Rubedo.Core.Fuse`, which makes these;
  nobody draws one.
  """
  @behaviour Rubedo.Core.Kind

  alias Rubedo.Core.Kind

  @impl true
  def ports(%{members: [head | _] = members}) do
    %{
      in: for(port <- head.module.ports(head.config).in, do: %{port | name: "0:" <> port.name}),
      out:
        for %{n: n, module: module, config: config, link: link} <- members,
            port <- module.ports(config).out ++ [%{name: Kind.fail_port()}],
            not match?({out, _} when out == port.name, link) do
          %{port | name: "#{n}:#{port.name}"}
        end
    }
  end

  @impl true
  def effect(_config), do: :pure

  @impl true
  def init(%{members: members, fail_wired: fail_wired}, _context) do
    state = %{
      members: Map.new(members, &{&1.n, Map.put(&1, :user, nil)}),
      fail_wired: fail_wired,
      out: []
    }

    state =
      Enum.reduce(members, state, fn %{n: n, module: module, config: config, path: path}, state ->
        {:ok, actions, user} = module.init(config, %{path: path})
        state |> put_in([:members, n, :user], user) |> route(n, actions)
      end)

    {:ok, Enum.reverse(state.out), %{state | out: []}}
  end

  @impl true
  def handle("0:" <> port, payload, state) do
    state = feed(state, 0, port, payload)
    {:ok, Enum.reverse(state.out), %{state | out: []}}
  end

  # one message into the run's nth box, and on through as far as it goes
  defp feed(state, n, port, payload) do
    %{module: module, user: user, path: path, link: link} = Map.fetch!(state.members, n)

    case module.handle(port, payload, user) do
      {:ok, actions, user} ->
        state |> put_in([:members, n, :user], user) |> route(n, actions)

      {:fail, reason, user} ->
        fail = Kind.fail_port()

        if not match?({^fail, _}, link) and n not in state.fail_wired do
          raise "#{Enum.join(path, "/")} failed (#{inspect(reason)}) and nothing is wired to its fail port"
        end

        failure = %{"reason" => reason, "port" => port, "payload" => payload}
        state |> put_in([:members, n, :user], user) |> route(n, [{:emit, fail, failure}])
    end
  end

  defp route(state, n, actions) do
    %{link: link} = Map.fetch!(state.members, n)

    Enum.reduce(actions, state, fn {:emit, port, payload}, state ->
      case link do
        {^port, into} -> feed(state, n + 1, into, payload)
        _ -> %{state | out: [{:emit, "#{n}:#{port}", payload} | state.out]}
      end
    end)
  end
end
