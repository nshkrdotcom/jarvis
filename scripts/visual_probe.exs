# Synthetic qualification only, run in the existing Ollixir consumer. This is
# not a runtime adapter and cannot receive an image path or desktop capture.
defmodule JarvisVisualProbe do
  def run do
    {:error, _} = Inference.Message.new(%{role: :user, content: [%{type: "image"}]})
    IO.puts("INFERENCE_TEXT_BOUNDARY_VERIFIED")

    case System.get_env("JARVIS_PROBE_MODEL") do
      nil ->
        IO.puts("SYNTHETIC_VISION_NOT_RUN")

      model ->
        client =
          Ollixir.init(
            base_url: "http://127.0.0.1:11434",
            api_key: nil,
            redirect: false,
            retry: false,
            receive_timeout: 120_000
          )

        :local = Ollixir.locality(client)

        schema = %{
          "type" => "object",
          "additionalProperties" => false,
          "required" => ["left"],
          "properties" => %{"left" => %{"type" => "string", "enum" => ["red", "blue"]}}
        }

        for {left, right, expected} <- [
              {<<255, 0, 0>>, <<0, 0, 255>>, "red"},
              {<<0, 0, 255>>, <<255, 0, 0>>, "blue"}
            ] do
          image = png(left, right)

          descriptor = %{
            "media_type" => "image/png",
            "sha256" => Base.encode16(:crypto.hash(:sha256, image), case: :lower),
            "width" => 384,
            "height" => 256,
            "bytes" => byte_size(image)
          }

          true = Jarvis.Core.WorldModel.VisualSelection.matches_image?(descriptor, image)

          {:ok, response} =
            Ollixir.chat(client,
              model: model,
              stream: false,
              format: schema,
              options: %{temperature: 0, num_predict: 512},
              messages: [
                %{
                  role: "user",
                  content:
                    "Identify the color on the LEFT half of this image. Return JSON only with key left and value red or blue.",
                  images: [{:binary, image}]
                }
              ]
            )

          true = fetch(response, :done)
          message = fetch(response, :message)
          true = fetch(message, :tool_calls) in [nil, []]
          {:ok, %{"left" => ^expected} = result} = JSON.decode(fetch(message, :content))
          1 = map_size(result)
          IO.puts("Synthetic left panel: #{expected}")
        end

        IO.puts("SYNTHETIC_LOCAL_OLLIXIR_VISION_VERIFIED")
    end
  end

  defp png(left, right) do
    row = <<0>> <> :binary.copy(left, 192) <> :binary.copy(right, 192)
    header = <<384::32, 256::32, 8, 2, 0, 0, 0>>
    data = :zlib.compress(:binary.copy(row, 256))

    <<137, 80, 78, 71, 13, 10, 26, 10>> <>
      chunk("IHDR", header) <> chunk("IDAT", data) <> chunk("IEND", <<>>)
  end

  defp chunk(type, data) do
    payload = type <> data
    <<byte_size(data)::32, payload::binary, :erlang.crc32(payload)::32>>
  end

  defp fetch(map, key) when is_map(map), do: Map.get(map, key, Map.get(map, Atom.to_string(key)))
  defp fetch(_, _), do: nil
end

JarvisVisualProbe.run()
