defmodule NxQuantum.Interop.OpenQASM3CorpusTest do
  use ExUnit.Case, async: false

  import Bitwise

  alias NxQuantum.Adapters.Simulators.StateVector
  alias NxQuantum.Adapters.Simulators.StateVector.Float64Path
  alias NxQuantum.Adapters.Simulators.StateVector.State
  alias NxQuantum.Circuit
  alias NxQuantum.Estimator
  alias NxQuantum.GateOperation
  alias NxQuantum.TestSupport.DenseReference

  @fixture_dir Path.expand("../../fixtures/open_qasm3", __DIR__)
  @unsupported Path.expand("../../fixtures/open_qasm3_unsupported/manifest.json", __DIR__)
  @f32_tolerance 1.0e-6
  @f64_tolerance 1.0e-10
  @seed_sets [1201, 1202, 1203]

  test "pinned independent exporter corpus executes and roundtrips in both portable precisions" do
    Nx.with_default_backend(Nx.BinaryBackend, fn ->
      cases = load_corpus()
      errors = Enum.map(cases, &verify_portable_case/1)
      report(errors)
    end)
  end

  test "hand-authored unsupported corpus names constructs and source statements" do
    for %{"id" => id, "source" => source, "construct" => construct, "line" => line} <-
          @unsupported |> File.read!() |> JSON.decode!() do
      assert {:error, %{code: :unsupported_qasm_construct, construct: actual, line: ^line, statement: statement}} =
               Circuit.from_qasm(source),
             id

      assert Atom.to_string(actual) == construct, id
      assert String.trim(Enum.at(String.split(source, "\n"), line - 1)) == statement, id
    end
  end

  if Code.ensure_loaded?(EXLA) do
    alias NxQuantum.Adapters.Simulators.StateVector.CompiledEvolution

    test "raw asymmetric and parameterized imports run on actual selected EXLA host in both precisions" do
      assert {:ok, _} = Application.ensure_all_started(:exla)
      fixtures = Enum.filter(load_corpus(), &String.contains?(&1["id"], ["asymmetric", "seed1201_q4"]))
      assert length(fixtures) == 6

      for fixture <- fixtures, precision <- [:f32, :f64] do
        {circuit, expected} = import_fixture(fixture)
        tolerance = tolerance(precision)

        state =
          Nx.with_default_backend({EXLA.Backend, client: :host}, fn ->
            CompiledEvolution.evolve(circuit, precision: precision, compiler: EXLA, client: :host)
          end)

        assert state.data.__struct__ == EXLA.Backend
        assert state.data.buffer.client_name == :host
        assert Nx.type(state) == if(precision == :f64, do: {:c, 128}, else: {:c, 64})
        assert_state(state, expected, tolerance, fixture["id"])

        specs = [%{observable: :pauli_x, wire: 2}, %{observable: :pauli_z, wire: 0}]

        assert {:ok, result} =
                 Estimator.run(circuit, runtime_profile: :cpu_compiled, precision: precision, observables: specs)

        assert result.metadata.simulation.state_backend == :compiled
        assert Nx.type(result.values) == if(precision == :f64, do: {:f, 64}, else: {:f, 32})

        assert_expectations(result.values, expected, specs, circuit.qubits, tolerance, fixture["id"])
      end
    end
  end

  defp load_corpus do
    %{"versions" => versions, "requirements" => requirements, "cases" => cases} =
      @fixture_dir |> Path.join("manifest.json") |> File.read!() |> JSON.decode!()

    assert versions["qiskit"] == "2.6.1"
    assert versions["cirq"] == "1.7.0"
    assert versions["pennylane"] == "0.45.1"
    assert requirements["cirq-core"] == "1.7.0"
    assert requirements["numpy"] == "2.5.4"
    assert length(cases) == 35

    assert Enum.uniq_by(cases, & &1["id"]) == cases
    assert Enum.sort(Enum.uniq(Enum.map(cases, & &1["framework"]))) == ["cirq", "pennylane", "qiskit"]

    for framework <- ["cirq", "pennylane", "qiskit"], seed <- @seed_sets, qubits <- [2, 4, 6] do
      assert Enum.any?(cases, &(&1["framework"] == framework and &1["seed"] == seed and &1["qubits"] == qubits)),
             "missing corpus scenario: #{framework}/#{seed}/#{qubits}"
    end

    for framework <- ["cirq", "pennylane", "qiskit"] do
      assert Enum.any?(cases, &(&1["id"] == "#{framework}_asymmetric_q3"))
      assert Enum.any?(cases, &(&1["id"] == "#{framework}_wire0_x_q3"))
    end

    assert Enum.count(cases, & &1["terminal_measurement"]) == 2
    cases
  end

  defp import_fixture(fixture) do
    %{
      "id" => id,
      "qasm3" => qasm3,
      "sha256" => sha256,
      "qubits" => qubits,
      "terminal_measurement" => measured?,
      "source_order" => order,
      "state" => amplitudes
    } = fixture

    text = checked_source(qasm3, sha256)
    assert text =~ ~r/^OPENQASM 3(?:\.0)?;/m
    assert {:ok, circuit} = Circuit.from_qasm(text), id
    assert circuit.qubits == qubits, id
    assert circuit.measurement == nil, id
    assert circuit.metadata[:qasm_measurement] == :terminal_all == measured?, id
    assert length(amplitudes) == 1 <<< qubits, id
    assert fixture["wire_order"] == Enum.to_list(0..(qubits - 1)), id
    assert fixture["native_state_dtype"] == "complex128", id

    if fixture["framework"] == "pennylane" do
      qasm2 = checked_source(fixture["qasm2"], fixture["qasm2_sha256"])
      assert qasm2 =~ ~r/^OPENQASM 2(?:\.0)?;/m
      assert fixture["conversion_max_abs_error"] <= 1.0e-12, id
    end

    assert order == if(fixture["framework"] == "qiskit", do: "lsb_wire0", else: "msb_wire0"), id

    state = Nx.tensor(Enum.map(amplitudes, fn [real, imaginary] -> Complex.new(real, imaginary) end), type: {:c, 128})

    expected =
      case order do
        "lsb_wire0" -> state
        "msb_wire0" -> reverse_bits(state, qubits)
      end

    if String.contains?(id, "wire0_x") do
      assert_state(expected, Nx.tensor([0, 1, 0, 0, 0, 0, 0, 0], type: :c128), 1.0e-12, id)
    end

    if String.contains?(id, "asymmetric") do
      # Independently compute x2,h0,cx2→1,y1,swap0↔2,x0: amplitudes
      # only on basis 0 and 4, both equal up to a common phase.
      s = 1.0 / :math.sqrt(2.0)
      assert_state(expected, Nx.tensor([s, 0, 0, 0, s, 0, 0, 0], type: :c128), 1.0e-12, id)
    end

    {circuit, expected}
  end

  defp checked_source(path, sha256) do
    assert is_binary(path)
    assert Path.type(path) == :relative
    refute ".." in Path.split(path)
    text = File.read!(Path.join(@fixture_dir, path))
    assert Base.encode16(:crypto.hash(:sha256, text), case: :lower) == sha256, path
    text
  end

  # NxQuantum and Qiskit encode wire 0 as bit 0; Cirq and PennyLane serialize
  # axes in explicit wire order [0,1,...], making wire 0 the most significant.
  # Bit reversal is its own inverse and is independent of gate application.
  defp reverse_bits(state, qubits) do
    indices =
      for i <- 0..((1 <<< qubits) - 1) do
        Enum.reduce(0..(qubits - 1), 0, fn wire, bits ->
          bits <<< 1 ||| (i >>> wire &&& 1)
        end)
      end

    Nx.take(state, Nx.tensor(indices, type: :s64))
  end

  defp verify_portable_case(fixture) do
    {circuit, expected} = import_fixture(fixture)
    id = fixture["id"]

    assert {:ok, canonical} = Circuit.to_qasm(circuit), id
    assert {:ok, imported} = Circuit.from_qasm(canonical), id
    assert imported.operations == circuit.operations, id
    assert imported.metadata[:qasm_measurement] == circuit.metadata[:qasm_measurement], id
    assert {:ok, ^canonical} = Circuit.to_qasm(imported), id

    specs = [
      %{observable: :pauli_x, wire: circuit.qubits - 1},
      %{observable: :pauli_y, wire: 0},
      %{observable: :pauli_z, wire: 0}
    ]

    errors =
      for precision <- [:f32, :f64] do
        actual = evolve(circuit, precision)
        assert Nx.type(actual) == if(precision == :f64, do: {:c, 128}, else: {:c, 64}), id
        error = assert_state(actual, expected, tolerance(precision), id)
        assert_state(evolve(imported, precision), expected, tolerance(precision), id)

        assert {:ok, result} =
                 Estimator.run(circuit, runtime_profile: :cpu_portable, precision: precision, observables: specs),
               id

        assert Nx.type(result.values) == if(precision == :f64, do: {:f, 64}, else: {:f, 32}), id
        assert_expectations(result.values, expected, specs, circuit.qubits, tolerance(precision), id)
        {precision, error}
      end

    {fixture["framework"], Map.new(errors)}
  end

  defp evolve(circuit, :f32), do: StateVector.apply_gates(State.initial_state(circuit.qubits), circuit.operations, [])
  defp evolve(circuit, :f64), do: Float64Path.evolve(circuit)

  defp tolerance(:f32), do: @f32_tolerance
  defp tolerance(:f64), do: @f64_tolerance

  defp assert_state(actual, expected, tolerance, id) do
    actual = actual |> Nx.backend_transfer(Nx.BinaryBackend) |> Nx.as_type(:c128)
    expected = Nx.backend_transfer(expected, Nx.BinaryBackend)
    assert Nx.shape(actual) == Nx.shape(expected), id

    for state <- [actual, expected] do
      norm = state |> Nx.abs() |> Nx.pow(2) |> Nx.sum() |> Nx.to_number()
      assert_in_delta norm, 1.0, 2 * tolerance, id
    end

    overlap = Nx.sum(Nx.multiply(Nx.conjugate(expected), actual))
    magnitude = Nx.to_number(Nx.abs(overlap))
    assert magnitude > 0.5, "#{id}: phase alignment must not hide an orthogonal state"
    phase = Nx.divide(overlap, magnitude)
    error = actual |> Nx.subtract(Nx.multiply(expected, phase)) |> Nx.abs() |> Nx.reduce_max() |> Nx.to_number()

    assert error <= tolerance, "#{id}: max phase-aligned absolute amplitude error #{error} > #{tolerance}"
    error
  end

  defp assert_expectations(values, expected, specs, qubits, tolerance, id) do
    # Independent dense oracle has MSB wire 0, so use the external state in
    # that order with textbook single-wire Pauli matrices.
    assert Nx.shape(values) == {length(specs)}, id
    msb_state = reverse_bits(expected, qubits)

    for {spec, value} <- Enum.zip(specs, Nx.to_flat_list(Nx.backend_transfer(values, Nx.BinaryBackend))) do
      name = %{pauli_x: :x, pauli_y: :y, pauli_z: :z}[spec.observable]
      matrix = DenseReference.unitary(qubits, [GateOperation.new(name, [spec.wire])])

      reference =
        msb_state |> Nx.conjugate() |> Nx.multiply(Nx.dot(matrix, msb_state)) |> Nx.sum() |> Nx.real() |> Nx.to_number()

      assert_in_delta value, reference, tolerance, "#{id}: #{inspect(spec)} expectation"
    end
  end

  defp report(errors) do
    if System.get_env("NXQ_QASM_CORPUS_REPORT") == "1" do
      for {framework, rows} <- errors |> Enum.group_by(&elem(&1, 0), &elem(&1, 1)) |> Enum.sort() do
        IO.puts(
          "qasm_corpus framework=#{framework} cases=#{length(rows)} max_f32=#{Enum.max_by(rows, & &1.f32).f32} max_f64=#{Enum.max_by(rows, & &1.f64).f64}"
        )
      end
    end
  end
end
