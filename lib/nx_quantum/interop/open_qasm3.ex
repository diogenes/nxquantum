defmodule NxQuantum.Interop.OpenQASM3 do
  @moduledoc """
  Pure-Elixir OpenQASM 3 import and export for `NxQuantum.Circuit` (experimental).

  The emitted subset is the `stdgates.inc` gates that NxQuantum supports
  (`h`, `x`, `y`, `z`, `rx`, `ry`, `rz`, `cx`, `swap`), scalar angles printed
  as float literals, and an optional final measurement of every qubit.
  Import accepts finite numeric pi expressions and lowers SWAP to three CNOTs.
  Anything outside that subset returns a typed error that names the
  construct. Nothing is dropped silently.

  Output is a pure function of the circuit: the same circuit always yields
  byte-identical text.
  """

  alias NxQuantum.Circuit
  alias NxQuantum.GateOperation

  @single_qubit_gates %{h: "h", x: "x", y: "y", z: "z"}
  @rotation_gates [:rx, :ry, :rz]
  @two_qubit_gates %{cnot: "cx", swap: "swap"}

  @spec to_qasm(Circuit.t(), keyword()) :: {:ok, String.t()} | {:error, map()}
  def to_qasm(%Circuit{} = circuit, opts \\ []) do
    with :ok <- check_measurement(circuit),
         {:ok, measure?} <- export_measurement(circuit, opts),
         {:ok, gate_lines} <- gate_lines(circuit.operations) do
      qubits = circuit.qubits

      lines =
        ["OPENQASM 3.0;", ~s(include "stdgates.inc";), "qubit[#{qubits}] q;"] ++
          bit_declaration(measure?, qubits) ++
          gate_lines ++
          measurement_line(measure?)

      {:ok, Enum.join(lines, "\n") <> "\n"}
    end
  end

  defp check_measurement(%Circuit{measurement: nil}), do: :ok

  defp check_measurement(%Circuit{measurement: %{observable: observable, wire: wire}}) do
    {:error,
     %{
       code: :unsupported_qasm_construct,
       construct: :observable_measurement,
       observable: observable,
       wire: wire
     }}
  end

  defp export_measurement(circuit, opts) do
    imported? = Map.get(circuit.metadata, :qasm_measurement) == :terminal_all

    case Keyword.get(opts, :measure, imported?) do
      false when imported? -> unsupported(:measurement, %{reason: :cannot_discard_terminal_measurement})
      measure? when is_boolean(measure?) -> {:ok, measure?}
      value -> unsupported(:measurement, %{reason: :invalid_measure_option, value: value})
    end
  end

  defp bit_declaration(true, qubits), do: ["bit[#{qubits}] c;"]
  defp bit_declaration(false, _qubits), do: []

  defp measurement_line(true), do: ["c = measure q;"]
  defp measurement_line(false), do: []

  defp gate_lines(operations) do
    operations
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {operation, index}, {:ok, acc} ->
      case gate_line(operation, index) do
        {:ok, line} -> {:cont, {:ok, [line | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      {:error, _} = error -> error
    end
  end

  defp gate_line(%GateOperation{name: name, wires: [wire], params: params}, _index)
       when is_map_key(@single_qubit_gates, name) and map_size(params) == 0 do
    {:ok, "#{@single_qubit_gates[name]} q[#{wire}];"}
  end

  defp gate_line(%GateOperation{name: name, wires: [wire], params: params}, index) when name in @rotation_gates do
    case angle(name, params, index) do
      {:ok, literal} -> {:ok, "#{name}(#{literal}) q[#{wire}];"}
      {:error, _} = error -> error
    end
  end

  defp gate_line(%GateOperation{name: name, wires: [a, b], params: params}, _index)
       when is_map_key(@two_qubit_gates, name) and map_size(params) == 0 and a != b do
    {:ok, "#{@two_qubit_gates[name]} q[#{a}], q[#{b}];"}
  end

  defp gate_line(%GateOperation{name: name, wires: wires, params: params}, index) do
    unsupported(:gate, %{gate: name, wires: wires, params: params, operation_index: index})
  end

  defp angle(name, params, index) do
    case Map.keys(params) -- [:theta] do
      [] ->
        theta_literal(name, params, index)

      [parameter | _] ->
        unsupported(:unsupported_parameter, %{
          gate: name,
          parameter: parameter,
          operation_index: index
        })
    end
  end

  defp theta_literal(name, %{theta: %Nx.Tensor{} = tensor}, index) do
    if Nx.shape(tensor) == {} and tensor.vectorized_axes == [] do
      tensor |> Nx.to_number() |> float_literal(name, index)
    else
      unsupported(:non_scalar_parameter, %{
        gate: name,
        parameter: :theta,
        shape: Nx.shape(tensor),
        vectorized_axes: tensor.vectorized_axes,
        operation_index: index
      })
    end
  end

  defp theta_literal(name, %{theta: value}, index) when is_number(value) do
    float_literal(value, name, index)
  end

  defp theta_literal(name, params, index) do
    unsupported(:unbound_parameter, %{
      gate: name,
      parameter: :theta,
      value: Map.get(params, :theta),
      operation_index: index
    })
  end

  defp float_literal(value, name, index) when is_number(value) do
    {:ok, Float.to_string(value * 1.0)}
  rescue
    ArithmeticError ->
      unsupported(:non_finite_parameter, %{
        gate: name,
        parameter: :theta,
        reason: :not_representable_as_float,
        operation_index: index
      })
  end

  defp float_literal(value, name, index) when is_atom(value) do
    unsupported(:non_finite_parameter, %{
      gate: name,
      parameter: :theta,
      value: value,
      operation_index: index
    })
  end

  defp float_literal(value, name, index) do
    unsupported(:non_real_parameter, %{
      gate: name,
      parameter: :theta,
      value: value,
      operation_index: index
    })
  end

  defp unsupported(construct, details) do
    {:error, Map.merge(%{code: :unsupported_qasm_construct, construct: construct}, details)}
  end

  @known_single %{"h" => :h, "x" => :x, "y" => :y, "z" => :z}
  @known_rotation %{"rx" => :rx, "ry" => :ry, "rz" => :rz}
  @known_two_qubit %{"cx" => :cnot, "swap" => :swap}
  @number "[+-]?(?:[0-9]+(?:\\.[0-9]*)?|\\.[0-9]+)(?:[eE][+-]?[0-9]+)?"
  @angle_literal Regex.compile!("^#{@number}$")
  @pi_literal ~r/^([+-]?)pi$/
  @pi_expression Regex.compile!("^([+-]?)pi\\s*([*/])\\s*(#{@number})$")
  @number_times_pi Regex.compile!("^(#{@number})\\s*\\*\\s*([+-]?)pi$")
  @header ~r/^OPENQASM\s+3(\.0)?$/
  @include ~r/^include\s+"([^"]*)"$/
  @qubit_register ~r/^qubit\[(\d+)\]\s+([A-Za-z_]\w*)$/
  @single_gate ~r/^([a-z]+)\s+q\[(\d+)\]$/
  @rotation_gate ~r/^([a-z]+)\((.*)\)\s+q\[(\d+)\]$/
  @two_qubit_gate ~r/^([a-z]+)\s+q\[(\d+)\],\s*q\[(\d+)\]$/
  @bit_register ~r/^bit\[(\d+)\]\s+c$/
  @measurement ~r/^c\s*=\s*measure\s+q$/
  @indexed_measurement ~r/^c\[(\d+)\]\s*=\s*measure\s+q\[(\d+)\]$/
  @measurement_token ~r/^(?:measure\b|[A-Za-z_]\w*(?:\s*\[[^\]]*\])?\s*=\s*measure\b)/
  @unsupported_statements %{
    "if" => :if,
    "else" => :else,
    "while" => :while,
    "for" => :for,
    "gate" => :gate_definition,
    "def" => :def,
    "defcal" => :defcal,
    "reset" => :reset,
    "barrier" => :barrier,
    "delay" => :delay,
    "input" => :input,
    "output" => :output,
    "let" => :let,
    "const" => :const,
    "gphase" => :gphase,
    "pragma" => :pragma
  }

  @doc """
  Parses the OpenQASM 3 subset that `to_qasm/2` emits into a circuit.

  Accepts the header, `include "stdgates.inc";`, one `qubit[n] q;` register,
  the gates `h`, `x`, `y`, `z`, `rx`, `ry`, `rz`, `cx`, and `swap`, with
  scalar numeric and restricted finite pi angles, and `//` comments.
  Imported SWAPs are lowered to three CNOTs. Optional `bit[n] c;` plus a
  complete terminal identity measurement is recorded as
  `circuit.metadata[:qasm_measurement] == :terminal_all`, not as a Pauli
  observable. Export preserves the intent by default. Estimation uses the
  pre-measurement state, not a joint sample or collapsed state.

  Malformed input returns `:invalid_qasm`; constructs outside the subset
  return `:unsupported_qasm_construct`, naming the construct.
  """
  @spec from_qasm(String.t(), keyword()) :: {:ok, Circuit.t()} | {:error, map()}
  def from_qasm(text, opts \\ []) when is_binary(text) do
    text
    |> String.split(["\r\n", "\n"])
    |> Enum.with_index(1)
    |> Enum.map(fn {line, number} -> {number, strip_comment(line)} end)
    |> Enum.reject(fn {_number, line} -> line == "" end)
    |> Enum.reduce_while(
      {:ok, %{header: false, circuit: nil, bits: nil, measurement: nil, opts: Keyword.delete(opts, :qasm_measurement)}},
      fn {number, line}, {:ok, state} ->
        case parse_line(line, number, state) do
          {:ok, next} -> {:cont, {:ok, next}}
          {:error, _} = error -> {:halt, error}
        end
      end
    )
    |> finish()
  end

  defp strip_comment(line), do: line |> String.replace(~r{//.*$}, "") |> String.trim()

  defp parse_line(line, number, state) do
    construct = if state.header, do: unsupported_statement(line)

    cond do
      state.measurement != nil and not measurement_statement?(line) ->
        unsupported_at(:measurement, number, line, %{reason: :nonterminal_measurement})

      construct != nil ->
        unsupported_at(construct, number, line, %{})

      String.ends_with?(line, ";") ->
        line |> String.slice(0..-2//1) |> String.trim() |> statement(number, line, state)

      true ->
        invalid(number, line, :missing_semicolon)
    end
  end

  defp unsupported_statement(line) do
    [token | _] = Regex.split(~r/[\s(;{]/, line, parts: 2)
    Map.get(@unsupported_statements, token)
  end

  defp measurement_statement?(line), do: Regex.match?(@measurement_token, line)

  defp statement(body, number, raw, %{header: false} = state) do
    if Regex.match?(@header, body) do
      {:ok, %{state | header: true}}
    else
      invalid(number, raw, :missing_header)
    end
  end

  defp statement(body, number, raw, %{measurement: measurement} = state) when measurement != nil do
    measurement(body, number, raw, state)
  end

  defp statement(body, number, raw, state) do
    cond do
      String.starts_with?(body, "OPENQASM") -> invalid(number, raw, :duplicate_header)
      String.starts_with?(body, "include") -> include_statement(body, number, raw, state)
      String.starts_with?(body, "qubit") -> register(body, number, raw, state)
      String.starts_with?(body, "bit") -> bit_register(body, number, raw, state)
      measurement_statement?(body) -> measurement(body, number, raw, state)
      true -> gate(body, number, raw, state)
    end
  end

  defp include_statement(body, number, raw, state) do
    case Regex.run(@include, body) do
      [_, "stdgates.inc"] -> {:ok, state}
      [_, path] -> unsupported_at(:include, number, raw, %{path: path})
      nil -> invalid(number, raw, :malformed_include)
    end
  end

  defp register(body, number, raw, state) do
    case Regex.run(@qubit_register, body) do
      [_, digits, name] ->
        qubits = String.to_integer(digits)

        cond do
          state.circuit != nil ->
            unsupported_at(:multiple_registers, number, raw, %{})

          qubits < 1 ->
            invalid(number, raw, :invalid_qubit_count)

          name != "q" ->
            unsupported_at(:register_name, number, raw, %{name: name})

          true ->
            with :ok <- check_bit_width(state.bits, qubits) do
              {:ok, %{state | circuit: Circuit.new(Keyword.put(state.opts, :qubits, qubits))}}
            end
        end

      nil ->
        invalid(number, raw, :malformed_register)
    end
  end

  defp bit_register(body, number, raw, state) do
    case Regex.run(@bit_register, body) do
      [_, digits] ->
        size = String.to_integer(digits)
        bits = %{size: size, line: number, raw: raw}

        cond do
          state.bits != nil ->
            unsupported_at(:classical_bits, number, raw, %{reason: :multiple_registers})

          size < 1 ->
            unsupported_at(:classical_bits, number, raw, %{reason: :invalid_bit_count})

          state.circuit != nil and state.circuit.operations != [] ->
            unsupported_at(:classical_bits, number, raw, %{reason: :declaration_after_gate})

          true ->
            qubits = if state.circuit, do: state.circuit.qubits, else: size

            with :ok <- check_bit_width(bits, qubits) do
              {:ok, %{state | bits: bits}}
            end
        end

      nil ->
        unsupported_at(:classical_bits, number, raw, %{reason: :unsupported_bit_declaration})
    end
  end

  defp check_bit_width(nil, _qubits), do: :ok
  defp check_bit_width(%{size: size}, size), do: :ok

  defp check_bit_width(bits, qubits) do
    unsupported_at(:classical_bits, bits.line, bits.raw, %{reason: :bit_width_mismatch, bits: bits.size, qubits: qubits})
  end

  defp measurement(_body, number, raw, %{bits: nil}) do
    unsupported_at(:measurement, number, raw, %{reason: :missing_bit_declaration})
  end

  defp measurement(_body, number, raw, %{circuit: nil}) do
    unsupported_at(:measurement, number, raw, %{reason: :missing_qubit_declaration})
  end

  defp measurement(body, number, raw, state) do
    cond do
      Regex.match?(@measurement, body) and state.measurement == nil ->
        {:ok, %{state | measurement: %{kind: :whole}}}

      Regex.match?(@measurement, body) ->
        unsupported_at(:measurement, number, raw, %{reason: :duplicate_or_mixed_measurement})

      true ->
        case Regex.run(@indexed_measurement, body) do
          [_, c, q] -> indexed_measurement(String.to_integer(c), String.to_integer(q), number, raw, state)
          nil -> unsupported_at(:measurement, number, raw, %{reason: :unsupported_measurement_form})
        end
    end
  end

  defp indexed_measurement(c, q, number, raw, state) do
    measurement = state.measurement || %{kind: :indexed, wires: MapSet.new(), line: number, raw: raw}

    cond do
      c != q ->
        unsupported_at(:measurement, number, raw, %{reason: :nonidentity_mapping})

      q >= state.circuit.qubits ->
        unsupported_at(:measurement, number, raw, %{reason: :wire_out_of_range})

      measurement.kind != :indexed ->
        unsupported_at(:measurement, number, raw, %{reason: :duplicate_or_mixed_measurement})

      MapSet.member?(measurement.wires, q) ->
        unsupported_at(:measurement, number, raw, %{reason: :duplicate_wire})

      true ->
        {:ok, %{state | measurement: %{measurement | wires: MapSet.put(measurement.wires, q)}}}
    end
  end

  defp gate(_body, number, raw, %{circuit: nil}), do: invalid(number, raw, :missing_qubit_declaration)

  defp gate(body, number, raw, state) do
    case parse_gate(body) do
      {:ok, name, wires, params} -> add_gate(state, name, wires, params, number, raw)
      {:unknown, name} -> unsupported_at(:gate, number, raw, %{gate: name})
      {:bad_angle, name, text} -> unsupported_at(:unsupported_parameter, number, raw, %{gate: name, text: text})
      :malformed -> invalid(number, raw, :malformed_gate)
    end
  end

  defp parse_gate(body) do
    [name | _] = Regex.split(~r/[\s(]/, body, parts: 2)

    cond do
      Map.has_key?(@known_single, name) -> parse_single(name, body)
      Map.has_key?(@known_rotation, name) -> parse_rotation(name, body)
      Map.has_key?(@known_two_qubit, name) -> parse_two_qubit(name, body)
      true -> {:unknown, name}
    end
  end

  defp parse_single(name, body) do
    case Regex.run(@single_gate, body) do
      [_, _, wire] -> {:ok, @known_single[name], [String.to_integer(wire)], []}
      nil -> :malformed
    end
  end

  defp parse_rotation(name, body) do
    case Regex.run(@rotation_gate, body) do
      [_, _, text, wire] -> rotation(name, text, wire)
      nil -> :malformed
    end
  end

  defp parse_two_qubit(name, body) do
    case Regex.run(@two_qubit_gate, body) do
      [_, _, a, b] -> {:ok, @known_two_qubit[name], [String.to_integer(a), String.to_integer(b)], []}
      nil -> :malformed
    end
  end

  defp rotation(name, text, wire) do
    case parse_angle(text) do
      {:ok, theta} -> {:ok, @known_rotation[name], [String.to_integer(wire)], [theta: theta]}
      :error -> {:bad_angle, name, text}
    end
  end

  defp parse_angle(text) do
    text = String.trim(text)

    cond do
      Regex.match?(@angle_literal, text) ->
        parse_number(text)

      match = Regex.run(@pi_literal, text) ->
        [_, sign] = match
        {:ok, signed_pi(sign)}

      match = Regex.run(@pi_expression, text) ->
        [_, sign, operator, literal] = match

        with {:ok, value} <- parse_number(literal) do
          pi_arithmetic(signed_pi(sign), operator, value)
        end

      match = Regex.run(@number_times_pi, text) ->
        [_, literal, sign] = match

        with {:ok, value} <- parse_number(literal) do
          pi_arithmetic(signed_pi(sign), "*", value)
        end

      true ->
        :error
    end
  end

  defp parse_number(text) do
    case Float.parse(normalize_literal(text)) do
      {value, ""} -> {:ok, value}
      _ -> :error
    end
  rescue
    ArgumentError -> :error
  end

  defp signed_pi("-"), do: -:math.pi()
  defp signed_pi(_sign), do: :math.pi()

  defp pi_arithmetic(pi, operator, value) do
    case operator do
      "*" -> {:ok, pi * value}
      "/" -> {:ok, pi / value}
    end
  rescue
    ArithmeticError -> :error
  end

  defp normalize_literal(text) do
    text
    |> then(&Regex.replace(~r/^([+-]?)\./, &1, "\\g{1}0."))
    |> then(&Regex.replace(~r/(\d)\.(?=[eE]|$)/, &1, "\\g{1}.0"))
    |> then(&Regex.replace(~r/^([+-]?\d+)([eE])/, &1, "\\g{1}.0\\g{2}"))
  end

  defp add_gate(state, name, wires, params, number, raw) do
    qubits = state.circuit.qubits

    cond do
      Enum.any?(wires, &(&1 >= qubits)) ->
        invalid(number, raw, :wire_out_of_range)

      length(wires) == 2 and Enum.uniq(wires) != wires ->
        invalid(number, raw, :repeated_wire)

      true ->
        circuit = Enum.reduce(import_operations(name, wires, params), state.circuit, &Circuit.add_gate(&2, &1))
        {:ok, %{state | circuit: circuit}}
    end
  end

  # The simulator supports CNOT, not a standalone SWAP operation.
  defp import_operations(:swap, [a, b], []),
    do: [GateOperation.new(:cnot, [a, b]), GateOperation.new(:cnot, [b, a]), GateOperation.new(:cnot, [a, b])]

  defp import_operations(name, wires, params), do: [GateOperation.new(name, wires, params)]

  defp finish({:ok, %{header: false}}), do: {:error, %{code: :invalid_qasm, reason: :missing_header}}

  defp finish({:ok, %{circuit: nil}}), do: {:error, %{code: :invalid_qasm, reason: :missing_qubit_declaration}}

  defp finish({:ok, %{bits: bits, measurement: nil}}) when bits != nil do
    unsupported_at(:classical_bits, bits.line, bits.raw, %{reason: :unused_bit_declaration})
  end

  defp finish({:ok, %{circuit: circuit, measurement: %{kind: :indexed} = measurement}}) do
    if MapSet.size(measurement.wires) == circuit.qubits do
      {:ok, mark_terminal_measurement(circuit)}
    else
      unsupported_at(:measurement, measurement.line, measurement.raw, %{reason: :partial_measurement})
    end
  end

  defp finish({:ok, %{circuit: circuit, measurement: %{kind: :whole}}}), do: {:ok, mark_terminal_measurement(circuit)}
  defp finish({:ok, %{circuit: circuit}}), do: {:ok, circuit}
  defp finish({:error, _} = error), do: error

  defp mark_terminal_measurement(circuit),
    do: %{circuit | metadata: Map.put(circuit.metadata, :qasm_measurement, :terminal_all)}

  defp invalid(number, raw, reason) do
    {:error, %{code: :invalid_qasm, reason: reason, line: number, statement: raw}}
  end

  defp unsupported_at(construct, number, raw, details) do
    {:error,
     Map.merge(
       %{code: :unsupported_qasm_construct, construct: construct, line: number, statement: raw},
       details
     )}
  end
end
