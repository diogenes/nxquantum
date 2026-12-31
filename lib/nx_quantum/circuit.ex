defmodule NxQuantum.Circuit do
  @moduledoc """
  Domain aggregate for quantum circuit definition.
  """

  alias NxQuantum.Circuit.Error
  alias NxQuantum.Circuit.Validation
  alias NxQuantum.Estimator
  alias NxQuantum.GateOperation
  alias NxQuantum.Interop.OpenQASM3
  alias NxQuantum.Observables
  alias NxQuantum.Observables.Schema

  @enforce_keys [:qubits]
  defstruct qubits: nil, operations: [], measurement: nil, bindings: %{}, metadata: %{}

  @type measurement :: %{
          observable: Observables.observable(),
          wire: non_neg_integer()
        }

  @type t :: %__MODULE__{
          qubits: pos_integer(),
          operations: [GateOperation.t()],
          measurement: measurement() | nil,
          bindings: map(),
          metadata: map()
        }

  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    qubits = opts |> Keyword.get(:qubits, 1) |> Validation.validate_qubits!()

    %__MODULE__{qubits: qubits, metadata: Map.new(opts)}
  end

  @spec bind(t(), keyword() | map()) :: t()
  def bind(%__MODULE__{} = circuit, params) do
    normalized = Validation.normalize_params!(params)
    %{circuit | bindings: Map.merge(circuit.bindings, normalized)}
  end

  @spec add_gate(t(), GateOperation.t()) :: t()
  def add_gate(%__MODULE__{} = circuit, %GateOperation{} = operation) do
    Validation.validate_operation_wires_in_circuit!(operation.wires, circuit.qubits)
    %{circuit | operations: circuit.operations ++ [operation]}
  end

  @doc """
  Experimental. Exports the circuit as OpenQASM 3 text over the `stdgates.inc`
  subset. Pass `measure: true` to declare `bit[n] c;` and append `c = measure q;`.
  Imported complete terminal measurement intent is preserved by default;
  explicit `measure: false` returns a typed error rather than discarding it.

  Returns `{:error, %{code: :unsupported_qasm_construct, construct: _, ...}}`
  for any construct outside the subset. See `NxQuantum.Interop.OpenQASM3`.
  """
  @spec to_qasm(t(), keyword()) :: {:ok, String.t()} | {:error, map()}
  def to_qasm(%__MODULE__{} = circuit, opts \\ []), do: OpenQASM3.to_qasm(circuit, opts)

  @doc """
  Experimental. Parses OpenQASM 3 text over the same `stdgates.inc` subset as
  `to_qasm/2` into a circuit. Malformed input returns `:invalid_qasm`; anything
  outside the subset returns `:unsupported_qasm_construct`, naming it. Imported
  SWAPs become three CNOTs. A complete terminal identity measurement is
  recorded in `metadata[:qasm_measurement]` and is preserved by export.
  Estimation acts on the pre-measurement state; the metadata is not a Pauli
  observable or a request to sample joint counts. See `NxQuantum.Interop.OpenQASM3`.
  """
  @spec from_qasm(String.t(), keyword()) :: {:ok, t()} | {:error, map()}
  def from_qasm(text, opts \\ []) when is_binary(text), do: OpenQASM3.from_qasm(text, opts)

  @spec expectation(t(), keyword()) :: Nx.Tensor.t()
  def expectation(%__MODULE__{} = circuit, opts \\ []) do
    observable = Keyword.fetch!(opts, :observable)
    wire = Keyword.fetch!(opts, :wire)

    measurement =
      case Schema.measurement(observable, wire, circuit.qubits) do
        {:ok, measurement} ->
          measurement

        {:error, %{code: code} = metadata} ->
          raise Error.new(code, Map.delete(metadata, :code))
      end

    circuit
    |> Map.put(:measurement, measurement)
    |> Estimator.expectation(opts)
  end
end
