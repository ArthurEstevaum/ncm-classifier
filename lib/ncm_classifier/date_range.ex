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
end
