defmodule NxQuantum.Adapters.Simulators.StateVector do
  @moduledoc """
  State-vector simulator adapter.

  Gate application and expectation primitives delegate to `Nx.Defn` kernels in
  NxQuantum.Adapters.Simulators.StateVector.State.
  """

  @behaviour NxQuantum.Ports.Simulator

  alias NxQuantum.Adapters.Simulators.StateVector.CompiledEvolution
  alias NxQuantum.Adapters.Simulators.StateVector.EvolutionStrategy
  alias NxQuantum.Adapters.Simulators.StateVector.EvolvedStateCache
  alias NxQuantum.Adapters.Simulators.StateVector.Float64Path
  alias NxQuantum.Adapters.Simulators.StateVector.KeyEncoder
  alias NxQuantum.Adapters.Simulators.StateVector.Matrices
  alias NxQuantum.Adapters.Simulators.StateVector.PauliExpval
  alias NxQuantum.Adapters.Simulators.StateVector.State
  alias NxQuantum.Circuit
  alias NxQuantum.GateOperation
  alias NxQuantum.Ports.Simulator
  alias NxQuantum.Runtime.Detection

  @type state_vector :: Nx.Tensor.t()

  @generic_expectation_path %{
    expectation_path: :generic,
    fused_kernel: %{requested_kernel: :unknown, selected_kernel: :unknown, reason: :not_applicable}
  }

  @impl true
  @spec expectation(Circuit.t(), keyword()) :: Nx.Tensor.t()
  def expectation(%Circuit{} = circuit, opts) do
    {value, _facts} = expectation_with_simulation(circuit, opts)
    value
  end

  @impl true
  @spec expectation_with_simulation(Circuit.t(), keyword()) :: {Nx.Tensor.t(), map()}
  def expectation_with_simulation(%Circuit{measurement: nil}, _opts) do
    raise ArgumentError, "measurement not set; call Circuit.expectation/2 with observable and wire"
  end

  def expectation_with_simulation(%Circuit{} = circuit, opts) do
    case precision!(opts) do
      :f32 -> expectation_f32(circuit, opts)
      :f64 -> expectation_f64(circuit, opts)
    end
  end

  defp expectation_f32(%Circuit{} = circuit, opts) do
    %{observable: observable, wire: wire} = circuit.measurement
    {state, run} = evolve_with_cache(circuit, opts)
    value = expectation_for_observable(state, observable, wire, circuit.qubits)
    {Nx.as_type(value, {:f, 32}), simulation_facts(run, @generic_expectation_path)}
  end

  # Experimental float64 path (H2.4 slice 1). Self-contained: no shared plan or evolved-state cache.
  defp expectation_f64(%Circuit{} = circuit, opts) do
    if Keyword.get(opts, :shots) != nil do
      raise ArgumentError, "precision: :f64 does not support shots yet; use precision: :f32 for sampled runs"
    end

    %{observable: observable, wire: wire} = circuit.measurement

    {value, state} =
      with_f64_execution(opts, fn evolve, scalar, _batch ->
        Float64Path.expectation_with_state(circuit, observable, wire, evolve, scalar)
      end)

    run = %{cache_status: :bypass, evolution_path: :complex, state_backend: state_backend(state)}
    {value, simulation_facts(run, @generic_expectation_path)}
  end

  defp with_f64_execution(opts, fun) do
    case compiled_client(opts) do
      {:ok, client} ->
        backend = {exla_backend_module(), client: client}

        Nx.with_default_backend(backend, fn ->
          compile_opts = [compiler: exla_compiler_module(), client: client]
          evolve = fn circuit -> CompiledEvolution.evolve(circuit, Keyword.put(compile_opts, :precision, :f64)) end

          scalar = fn state, observable, wire, qubits ->
            CompiledEvolution.f64_expectations(
              state,
              [%{observable: observable, wire: wire}],
              qubits,
              Keyword.put(compile_opts, :scalar?, true)
            )
          end

          batch = fn state, specs, qubits -> CompiledEvolution.f64_expectations(state, specs, qubits, compile_opts) end
          fun.(evolve, scalar, batch)
        end)

      :portable ->
        fun.(&Float64Path.evolve/1, &Float64Path.expectation_from_state/4, &Float64Path.expectations_from_state/3)
    end
  end

  defp precision!(opts) do
    case Keyword.get(opts, :precision, :f32) do
      precision when precision in [:f32, :f64] -> precision
      other -> raise ArgumentError, "precision must be :f32 or :f64, got: #{inspect(other)}"
    end
  end

  @impl true
  @spec expectations(Circuit.t(), [map()], keyword()) :: Nx.Tensor.t()
  def expectations(%Circuit{} = circuit, observable_specs, opts) when is_list(observable_specs) do
    {values, _facts} = expectations_with_simulation(circuit, observable_specs, opts)
    values
  end

  @impl true
  @spec expectations_with_simulation(Circuit.t(), [map()], keyword()) :: {Nx.Tensor.t(), map()}
  def expectations_with_simulation(%Circuit{} = circuit, observable_specs, opts) when is_list(observable_specs) do
    case precision!(opts) do
      :f32 -> expectations_f32(circuit, observable_specs, opts)
      :f64 -> expectations_f64(circuit, observable_specs, opts)
    end
  end

  defp expectations_f64(circuit, observable_specs, opts) do
    if Keyword.get(opts, :shots) != nil do
      raise ArgumentError, "precision: :f64 does not support shots yet; use precision: :f32 for sampled runs"
    end

    if observable_specs == [] do
      {Nx.tensor([], type: {:f, 64}), Simulator.unreported_facts()}
    else
      {values, state} =
        with_f64_execution(opts, fn evolve, _scalar, batch ->
          Float64Path.expectations_with_state(circuit, observable_specs, evolve, batch)
        end)

      run = %{cache_status: :bypass, evolution_path: :complex, state_backend: state_backend(state)}
      {values, simulation_facts(run, @generic_expectation_path)}
    end
  end

  defp expectations_f32(circuit, observable_specs, opts) do
    if observable_specs == [] do
      {Nx.tensor([], type: {:f, 32}), Simulator.unreported_facts()}
    else
      {state, run} = evolve_with_cache(circuit, opts)
      maybe_bitmask_terms = Enum.map(observable_specs, &PauliExpval.term_for_observable(&1.observable, &1.wire))

      {values, path} =
        if Enum.all?(maybe_bitmask_terms, &is_map/1) do
          maybe_bitmask_terms
          |> PauliExpval.plan(circuit.qubits, opts)
          |> then(&PauliExpval.expectations_with_plan_and_path(state, &1, opts))
        else
          values =
            Enum.map(observable_specs, fn %{observable: observable, wire: wire} ->
              expectation_for_observable(state, observable, wire, circuit.qubits)
            end)

          {values, @generic_expectation_path}
        end

      {values |> Nx.stack() |> Nx.as_type({:f, 32}), simulation_facts(run, path)}
    end
  end

  @impl true
  @spec vectorized_expectations([Circuit.t()], keyword()) :: {:ok, Nx.Tensor.t()} | :unsupported
  def vectorized_expectations(circuits, opts) do
    if precision!(opts) == :f64 and Keyword.get(opts, :shots) == nil and compiled_client(opts) == :portable do
      Float64Path.vectorized_expectations(circuits)
    else
      :unsupported
    end
  end

  @impl true
  @spec apply_gates(state_vector(), [GateOperation.t()], keyword()) :: state_vector()
  def apply_gates(%Nx.Tensor{} = state, operations, _opts) when is_list(operations) do
    State.apply_operations(state, operations)
  end

  defp expectation_for_observable(state, :pauli_x, wire, qubits),
    do: PauliExpval.expectation(state, PauliExpval.term_for_observable(:pauli_x, wire), qubits)

  defp expectation_for_observable(state, :pauli_y, wire, qubits),
    do: PauliExpval.expectation(state, PauliExpval.term_for_observable(:pauli_y, wire), qubits)

  defp expectation_for_observable(state, :pauli_z, wire, qubits), do: State.expectation_pauli_z(state, wire, qubits)

  defp expectation_for_observable(state, observable, wire, qubits) do
    observable_matrix = Matrices.observable_matrix(observable, wire, qubits)
    State.expectation_from_state(state, observable_matrix)
  end

  # Returns the state and what happened to it in this call. A cache hit reuses a state that an
  # earlier call evolved, so no evolution path is reported for it.
  defp evolve_with_cache(%Circuit{} = circuit, opts) do
    mode = compiled_client(opts)

    if cache_evolved_state?(circuit, opts) do
      cache_key = evolved_state_cache_key(circuit, opts, mode)

      {state, cache_status} =
        EvolvedStateCache.fetch_with_status(cache_key, fn -> evolve_state(circuit, opts, mode) end, opts)

      path = if cache_status == :miss, do: evolution_path(circuit, mode)
      {state, %{cache_status: cache_status, evolution_path: path, state_backend: state_backend(state)}}
    else
      state = evolve_state(circuit, opts, mode)

      run = %{
        cache_status: :bypass,
        evolution_path: evolution_path(circuit, mode),
        state_backend: state_backend(state)
      }

      {state, run}
    end
  end

  defp evolve_state(%Circuit{} = circuit, opts, mode) do
    case mode do
      {:ok, client} ->
        CompiledEvolution.evolve(circuit, compiler: exla_compiler_module(), client: client)

      :portable ->
        {_path, evolved} = EvolutionStrategy.evolve_with_path(circuit)
        maybe_apply_runtime_backend(evolved, opts)
    end
  end

  defp evolution_path(circuit, mode) do
    case mode do
      {:ok, _client} -> :complex
      :portable -> EvolutionStrategy.path_for(circuit)
    end
  end

  defp compiled_client(opts) do
    case runtime_backend(opts) do
      {backend, backend_opts} when is_list(backend_opts) ->
        client = Keyword.get(backend_opts, :client)

        if backend == exla_backend_module() and Code.ensure_loaded?(exla_compiler_module()) and
             exla_client_available?(client) do
          {:ok, client}
        else
          :portable
        end

      _ ->
        :portable
    end
  end

  defp exla_compiler_module, do: :"Elixir.EXLA"

  defp exla_client_available?(client) when client in [:host, :cuda] do
    profile = if client == :host, do: :cpu_compiled, else: :nvidia_gpu_compiled
    Detection.default_profile_available?(profile) and native_exla_client_available?(client)
  end

  defp exla_client_available?(_), do: false

  defp native_exla_client_available?(client) do
    module = :"Elixir.EXLA.Client"
    platforms = :erlang.apply(module, :get_supported_platforms, [])

    case Map.fetch(platforms, client) do
      {:ok, device_count} when is_integer(device_count) and device_count > 0 ->
        _ = :erlang.apply(module, :fetch!, [client])
        true

      _ ->
        false
    end
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  defp simulation_facts(run, path) do
    %{
      method: :state_vector,
      evolution_path: run.evolution_path,
      state_backend: run.state_backend,
      cache_status: run.cache_status,
      expectation_path: path.expectation_path,
      fused_kernel: path.fused_kernel
    }
  end

  # Neutral label for the state's backend. The Nx backend module itself never leaves the adapter.
  defp state_backend(%Nx.Tensor{data: %{__struct__: Nx.BinaryBackend}}), do: :portable

  defp state_backend(%Nx.Tensor{data: %{__struct__: backend}}) do
    if backend == exla_backend_module(), do: :compiled, else: :other
  end

  defp cache_evolved_state?(%Circuit{qubits: qubits}, opts) do
    Keyword.get(opts, :cache_evolved_state, true) and qubits <= 10
  end

  defp evolved_state_cache_key(%Circuit{} = circuit, opts, mode) do
    profile_id =
      case Keyword.get(opts, :runtime_profile) do
        %{id: id} when is_atom(id) -> id
        id when is_atom(id) -> id
        _ -> :cpu_portable
      end

    key = {:evolved_state, profile_id, circuit.qubits, KeyEncoder.execution_plan_key(circuit.operations)}

    case runtime_backend(opts) do
      {backend, _backend_opts} -> if backend == exla_backend_module(), do: {key, mode}, else: key
      _ -> key
    end
  end

  defp maybe_apply_runtime_backend(%Nx.Tensor{} = state, opts) do
    case runtime_backend(opts) do
      nil ->
        state

      Nx.BinaryBackend ->
        state

      {backend, backend_opts} = destination when is_list(backend_opts) ->
        if backend == exla_backend_module() do
          state
        else
          Nx.backend_transfer(state, destination)
        end

      backend ->
        Nx.backend_transfer(state, backend)
    end
  rescue
    _ -> state
  end

  defp runtime_backend(opts) do
    case Keyword.get(opts, :runtime_profile) do
      %{backend: backend, id: id} ->
        backend_with_client(id, backend)

      %{id: id} when is_atom(id) ->
        default_backend_for_profile(id)

      id when is_atom(id) ->
        default_backend_for_profile(id)

      _ ->
        Nx.BinaryBackend
    end
  end

  defp default_backend_for_profile(:cpu_compiled), do: backend_with_client(:cpu_compiled, exla_backend_module())

  defp default_backend_for_profile(:nvidia_gpu_compiled),
    do: backend_with_client(:nvidia_gpu_compiled, exla_backend_module())

  defp default_backend_for_profile(_profile_id), do: Nx.BinaryBackend

  defp backend_with_client(profile_id, backend) when is_atom(backend) do
    if backend == exla_backend_module() do
      client = if profile_id == :nvidia_gpu_compiled, do: :cuda, else: :host
      {backend, client: client}
    else
      backend
    end
  end

  defp exla_backend_module, do: :"Elixir.EXLA.Backend"
end
