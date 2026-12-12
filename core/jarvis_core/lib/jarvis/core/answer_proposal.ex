defmodule Jarvis.Core.AnswerProposal do
  @moduledoc "RAM-only cited answer proposals; quotations are byte-checked and hypotheses stay inferred."
  def schema(refs) do
    object(%{
      "claims" => %{
        "type" => "array",
        "maxItems" => 8,
        "items" =>
          object(%{
            "basis" => %{"enum" => ~w(quote hypothesis)},
            "text" => %{"type" => "string", "maxLength" => 512},
            "refs" => %{
              "type" => "array",
              "minItems" => 1,
              "maxItems" => 4,
              "items" => %{"enum" => refs}
            }
          })
      },
      "unresolved" => %{
        "type" => "array",
        "maxItems" => 4,
        "items" => %{"type" => "string", "maxLength" => 512}
      }
    })
  end

  def validate(%{"claims" => claims, "unresolved" => unknown} = data, refs)
      when map_size(data) == 2 and is_list(claims) and length(claims) <= 8 and is_list(unknown) and
             length(unknown) <= 4 do
    if Enum.all?(unknown, &text?/1) and Enum.all?(claims, &claim?(&1, refs)) do
      {:ok, data}
    else
      {:error, :unsupported_answer}
    end
  end

  def validate(_, _), do: {:error, :invalid_answer}

  defp claim?(%{"basis" => basis, "text" => text, "refs" => names} = c, refs)
       when map_size(c) == 3 and is_list(names) and length(names) in 1..4 do
    text?(text) and Enum.uniq(names) == names and Enum.all?(names, &Map.has_key?(refs, &1)) and
      supported_claim?(basis, names, refs, text)
  end

  defp claim?(_, _), do: false
  defp text?(text), do: is_binary(text) and byte_size(text) in 1..1024 and String.valid?(text)

  defp object(properties),
    do: %{
      "type" => "object",
      "properties" => properties,
      "required" => Map.keys(properties),
      "additionalProperties" => false
    }

  defp supported_claim?(basis, names, refs, text) do
    case basis do
      "quote" -> length(names) == 1 and String.contains?(refs[hd(names)].bytes, text)
      "hypothesis" -> true
      _ -> false
    end
  end
end
