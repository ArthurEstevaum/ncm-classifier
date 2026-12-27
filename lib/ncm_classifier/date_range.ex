defmodule NcmClassifier.DateRange do
  use Ecto.Type

  @impl true
  def type, do: :daterange

  @impl true
  def cast(%Postgrex.Range{lower: :empty}), do: :error

  def cast({start_date, nil}) when is_struct(start_date, Date) do
    {:ok,
     %Postgrex.Range{
       lower: start_date,
       upper: :unbound,
       lower_inclusive: true,
       upper_inclusive: false
     }}
  end

  def cast({start_date, end_date})
      when is_struct(start_date, Date) and is_struct(end_date, Date) do
    normalized_end_date = Date.add(end_date, 1)

    if Date.compare(start_date, normalized_end_date) == :lt do
      {:ok,
       %Postgrex.Range{
         lower: start_date,
         upper: normalized_end_date,
         lower_inclusive: true,
         upper_inclusive: false
       }}
    else
      :error
    end
  end

  def cast(%Postgrex.Range{} = range) do
    {:ok, range}
  end

  def cast(_), do: :error

  @impl true
  def load(%Postgrex.Range{lower: :empty}), do: :error

  def load(%Postgrex.Range{} = value) do
    {:ok, value}
  end

  def load(_), do: :error

  @impl true
  def dump(%Postgrex.Range{lower: :empty}), do: :error

  def dump(%Postgrex.Range{} = value) do
    {:ok, value}
  end

  def dump(_), do: :error

  @doc """
  Devolve o intervalo como um leitor o entende: duas datas **inclusivas**, com
  `nil` no lugar de limite aberto.

  É o inverso da convenção aplicada no `cast/1`. Como o range é armazenado
  semiaberto (`[)`), o `upper` guardado é o dia *seguinte* ao último dia de
  vigência — a subtração de um dia acontece aqui, e só aqui, para que nenhum
  consumidor precise conhecer a convenção.

  Um intervalo vazio não tem fronteiras inclusivas e levanta: ele é proibido
  pela check constraint e recusado no `load/1`, então chegar aqui é defeito.
  """
  @spec to_bounds(Postgrex.Range.t()) :: {Date.t() | nil, Date.t() | nil}
  def to_bounds(%Postgrex.Range{lower: lower, upper: upper}) do
    {inclusive_lower(lower), inclusive_upper(upper)}
  end

  defp inclusive_lower(:unbound), do: nil
  defp inclusive_lower(%Date{} = date), do: date

  defp inclusive_upper(:unbound), do: nil
  defp inclusive_upper(%Date{} = date), do: Date.add(date, -1)
end
