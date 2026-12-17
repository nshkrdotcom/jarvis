defmodule Jarvis.Core.SourceItem do
  @moduledoc "Closed retained representations. Adapters cannot invent schemas or fidelity."
  alias Jarvis.Contracts.EvidenceIdentity

  @purposes ~w(capture retain owner_display saved_read index extract interpret project answer)
  @representations %{
    "editor" => ~w(editor.text editor.measured),
    "desktop" => ~w(desktop.measured desktop.events desktop.content desktop.visual),
    "workspace" => ~w(workspace.events),
    "audio" => ~w(audio.chunks),
    "activitywatch" => ~w(activitywatch.event),
    "bookmark" => ~w(bookmark.record),
    "runner" => ~w(runner.report),
    "archive" => ~w(archive.text)
  }

  def representation?("workstation", representation),
    do: Jarvis.Core.Workstation.representation?(representation)

  def representation?(adapter, representation),
    do: representation in Map.get(@representations, adapter, [])

  def rules?(rules, locator, adapter) when is_list(rules) do
    Enum.all?(rules, fn
      %{"purpose" => purpose, "locator" => ^locator, "representation" => representation} = rule ->
        map_size(rule) == 3 and purpose in @purposes and representation?(adapter, representation)

      _ ->
        false
    end) and Enum.uniq(rules) == rules
  end

  def rules?(_, _, _), do: false

  def allowed?(
        %{adapter: adapter, representation: representation, locator: _, rules: _} = p,
        purpose
      ) do
    with {:ok, rules} <- JSON.decode(p.rules), true <- rules?(rules, p.locator, adapter) do
      %{"purpose" => purpose, "locator" => p.locator, "representation" => representation} in rules
    else
      _ -> false
    end
  end

  def allowed?(_, _), do: false

  # Export resources are opaque identities scoped to an explicitly enrolled
  # locator. The host resolves them; the identity is not an executable path.
  @multi_resource ~w(activitywatch.event bookmark.record runner.report archive.text workspace.events)
  def resource_id(locator, key) when is_binary(locator) do
    digest = :crypto.hash(:sha256, :erlang.term_to_binary({locator, key}, [:deterministic]))
    locator <> ":" <> Base.encode16(digest, case: :lower)
  end

  @desktop ~w(desktop.measured desktop.events desktop.content desktop.visual)
  def resource_allowed?(representation, locator, resource)
      when representation in @desktop and is_binary(locator) and is_binary(resource) do
    case String.split(resource, ":", parts: 2) do
      [^locator] -> true
      [^locator, window] -> Regex.match?(~r/\A[0-9a-f]{32}\z/, window)
      _ -> false
    end
  end

  def resource_allowed?(representation, locator, resource)
      when is_binary(locator) and is_binary(resource) do
    if representation in @multi_resource or
         Jarvis.Core.Workstation.representation?(representation) do
      case String.split(resource, ":", parts: 2) do
        [^locator, suffix] -> Regex.match?(~r/\A[0-9a-f]{64}\z/, suffix)
        _ -> false
      end
    else
      resource == locator
    end
  end

  def resource_allowed?(_, _, _), do: false

  def valid?(%EvidenceIdentity{schema: 1} = item, %{
        adapter: adapter,
        representation: representation,
        locator: locator
      }) do
    resource_allowed?(representation, locator, item.resource) and resource_matches?(item, locator) and
      item.representation == representation and
      representation?(adapter, representation) and
      valid_time?(item) and
      if(adapter == "workstation",
        do: Jarvis.Core.Workstation.valid?(item, locator),
        else: valid_representation?(item)
      )
  end

  def valid?(_, _), do: false

  defp resource_matches?(%{representation: rep, fields: fields, resource: resource}, locator)
       when rep in @desktop do
    case fields do
      %{"window" => window} when is_binary(window) -> resource == locator <> ":" <> window
      _ -> resource == locator
    end
  end

  defp resource_matches?(
         %{
           representation: "workspace.events",
           resource: resource,
           fields: %{"workspace" => workspace, "resource" => file}
         },
         locator
       ) do
    workspace == locator and resource == resource_id(locator, file)
  end

  defp resource_matches?(_, _), do: true

  defp valid_time?(%{occurred_us: nil, time_basis: "unknown", uncertainty_us: nil}), do: true

  defp valid_time?(%{occurred_us: t, time_basis: "source_utc", uncertainty_us: nil}),
    do: is_integer(t) and t < 9_223_372_036_854_775_807

  defp valid_time?(%{occurred_us: t, time_basis: basis, uncertainty_us: u})
       when basis in ~w(source_offset observed_by_host),
       do: is_integer(t) and t < 9_223_372_036_854_775_807 and is_integer(u) and u >= 0

  defp valid_time?(_), do: false

  defp valid_representation?(%{
         kind: "editor.change",
         representation: "editor.text",
         fields: fields,
         occurred_us: t,
         time_basis: basis,
         origins: [[_, pos, pos, nil, t, stop]],
         parts: parts
       })
       when basis in ~w(source_utc observed_by_host) and is_integer(t) and stop == t + 1,
       do: fields == %{} and text_part?(parts, 65_536)

  defp valid_representation?(%{
         kind: "editor.lifecycle",
         representation: "editor.text",
         fields: fields,
         parts: []
       }),
       do:
         fields?(
           fields,
           %{"operation" => {:enum, ~w(save_notified closed)}, "version" => :nonnegative},
           %{}
         )

  defp valid_representation?(%{
         kind: "editor.change",
         representation: "editor.measured",
         fields: fields,
         parts: []
       }),
       do:
         fields?(
           fields,
           %{"operation" => {:enum, ~w(open change save close)}, "version" => :nonnegative},
           %{}
         )

  defp valid_representation?(%{
         kind: "desktop.window",
         representation: rep,
         fields: fields,
         parts: []
       })
       when rep in ~w(desktop.measured desktop.events desktop.content),
       do:
         fields?(
           fields,
           %{
             "window" => :id,
             "transition" => {:enum, ~w(open close focus geometry display unknown)}
           },
           %{"application" => :id, "title" => :text}
         )

  defp valid_representation?(%{
         kind: "desktop.accessibility",
         representation: rep,
         fields: fields,
         parts: []
       })
       when rep in ~w(desktop.measured desktop.events desktop.content),
       do:
         fields?(
           fields,
           %{
             "window" => :id,
             "control" => :id,
             "role" => {:enum, ~w(invoke blocker queue_ack interaction unknown)},
             "protected" => {:enum, [false]}
           },
           %{"target" => :id, "name" => :text, "value" => :text}
         )

  defp valid_representation?(%{
         kind: "desktop.text",
         representation: "desktop.content",
         fields: fields,
         parts: parts
       }),
       do:
         fields?(
           fields,
           %{
             "window" => :id,
             "control" => :id,
             "mechanism" => {:enum, ~w(uia_name uia_value uia_text)},
             "protected" => {:enum, [false]},
             "coverage" => {:enum, ~w(complete partial)}
           },
           %{"target" => :id, "control_type" => :id}
         ) and text_part?(parts, 16_384)

  defp valid_representation?(%{
         kind: "desktop.lifecycle",
         representation: rep,
         fields: fields,
         parts: []
       })
       when rep in ~w(desktop.measured desktop.events desktop.content),
       do:
         fields?(
           fields,
           %{
             "state" =>
               {:enum, ~w(armed paused locked suspended source_restart withheld unavailable)}
           },
           %{}
         )

  defp valid_representation?(%{
         kind: "desktop.pointer",
         representation: "desktop.measured",
         fields: fields,
         parts: []
       }),
       do:
         fields?(
           fields,
           %{
             "window" => :id,
             "count" => :positive,
             "duration_us" => :nonnegative,
             "interaction" => {:enum, ~w(move button scroll unknown)}
           },
           %{
             "first_x" => :integer,
             "first_y" => :integer,
             "last_x" => :integer,
             "last_y" => :integer
           }
         )

  defp valid_representation?(%{
         kind: "desktop.key",
         representation: "desktop.measured",
         fields: fields,
         parts: []
       }),
       do:
         fields?(
           fields,
           %{
             "window" => :id,
             "transition" => {:enum, ~w(press release repeat)},
             "class" => {:enum, ~w(edit navigation shortcut other unknown)}
           },
           %{}
         )

  # Durable input uses desktop.measured classifications, never raw key codes.
  defp valid_representation?(%{
         kind: "desktop.pointer",
         representation: "desktop.events",
         fields: fields,
         parts: []
       }),
       do:
         fields?(
           fields,
           %{
             "window" => :id,
             "flags" => :u16,
             "button_flags" => :u16,
             "button_data" => :u16,
             "x" => :integer,
             "y" => :integer,
             "basis" => {:enum, ~w(relative absolute desktop window)}
           },
           %{}
         )

  defp valid_representation?(%{
         kind: "desktop.frame",
         representation: "desktop.visual",
         fields: fields,
         parts: parts
       }),
       do:
         fields?(
           fields,
           %{
             "window" => :id,
             "width" => :positive,
             "height" => :positive,
             "mechanism" => {:enum, ~w(wgc)},
             "protected" => {:enum, [false]},
             "coverage" => {:enum, ~w(complete partial)}
           },
           %{}
         ) and image_part?(parts) and frame_dimensions?(parts, fields)

  defp valid_representation?(%{
         kind: "activitywatch.event",
         representation: "activitywatch.event",
         fields: fields,
         parts: []
       }),
       do:
         fields?(fields, %{"bucket" => :id, "duration_us" => :nonnegative}, %{
           "application" => :id,
           "title" => :text,
           "url" => :url,
           "activity" => {:enum, ~w(active afk unknown)}
         })

  defp valid_representation?(%{
         kind: "bookmark.record",
         representation: "bookmark.record",
         fields: fields,
         parts: []
       }),
       do: fields?(fields, %{"url" => :url, "title" => :text}, %{"folder" => :text})

  defp valid_representation?(%{
         kind: "runner.case",
         representation: "runner.report",
         fields: fields,
         parts: []
       }),
       do:
         fields?(
           fields,
           %{
             "run" => :id,
             "case" => :text,
             "outcome" => {:enum, ~w(passed failed skipped error unknown)}
           },
           %{"duration_us" => :nonnegative, "suite" => :text, "revision" => :id}
         )

  defp valid_representation?(%{
         kind: "archive.import",
         representation: "archive.text",
         fields: fields,
         parts: parts
       }),
       do:
         fields?(
           fields,
           %{"format" => {:enum, ~w(text markdown transcript)}, "offset" => :nonnegative},
           %{}
         ) and
           archive_part?(parts, fields["offset"])

  # No command line, environment variables, clipboard, or arbitrary terminal
  # bytes are part of a guest grant. A reported result is not inferred success.
  defp valid_representation?(%{
         kind: "workspace.event",
         representation: "workspace.events",
         fields: f,
         parts: []
       }) do
    fields?(
      f,
      %{
        "workspace" => :id,
        "resource" => :id,
        "revision" => :id,
        "operation" => {:enum, ~w(checkout edit save run_start run_result)},
        "coverage" => {:enum, ~w(complete partial)}
      },
      %{"run" => :id, "outcome" => {:enum, ~w(passed failed cancelled unknown)}}
    ) and
      case f["operation"] do
        "run_start" -> Map.has_key?(f, "run") and not Map.has_key?(f, "outcome")
        "run_result" -> Map.has_key?(f, "run") and Map.has_key?(f, "outcome")
        _ -> not Map.has_key?(f, "run") and not Map.has_key?(f, "outcome")
      end
  end

  # Explicitly enrolled audio only; bounded lossless source chunks. Speech
  # recognition produces derived text, never a source_text original.
  defp valid_representation?(%{
         kind: "audio.chunk",
         representation: "audio.chunks",
         fields: f,
         parts: parts
       }) do
    fields?(
      f,
      %{
        "device" => :id,
        "incarnation" => :id,
        "first_sample" => :nonnegative,
        "sample_count" => :positive,
        "sample_rate" => {:enum, [8000, 16_000, 22_050, 24_000, 44_100, 48_000, 96_000]},
        "channels" => {:enum, [1, 2]},
        "sample_format" => {:enum, ~w(s16le s24le s32le f32le)},
        "protected" => {:enum, [false]}
      },
      %{}
    ) and f["sample_count"] <= f["sample_rate"] and
      case parts do
        [%{key: "audio", media: "audio/pcm", fidelity: "bytes", bytes: b, extent: nil} = p] ->
          size = %{"s16le" => 2, "s24le" => 3, "s32le" => 4, "f32le" => 4}[f["sample_format"]]

          map_size(p) == 5 and is_binary(b) and byte_size(b) <= 32_768 and
            byte_size(b) == f["sample_count"] * f["channels"] * size

        _ ->
          false
      end
  end

  defp valid_representation?(_), do: false

  defp text_part?(
         [
           %{key: "text", media: "text/plain", fidelity: "source_text", bytes: text, extent: nil} =
             p
         ],
         max
       ),
       do: map_size(p) == 5 and is_binary(text) and byte_size(text) <= max and String.valid?(text)

  defp text_part?(_, _), do: false

  defp archive_part?(
         [
           %{
             key: "text",
             media: "text/plain",
             fidelity: "source_text",
             bytes: text,
             extent: [offset, stop]
           } = p
         ],
         offset
       ),
       do:
         map_size(p) == 5 and is_binary(text) and byte_size(text) in 1..16_384 and
           String.valid?(text) and stop == offset + byte_size(text)

  defp archive_part?(_, _), do: false

  # A real PNG decoder must additionally check the bounded decoded allocation,
  # CRCs, full stream and device target. Header agreement alone is not trust.
  defp frame_dimensions?(
         [%{bytes: <<137, 80, 78, 71, 13, 10, 26, 10, 13::32, "IHDR", w::32, h::32, _::binary>>}],
         %{"width" => w, "height" => h}
       ),
       do: w in 1..8192 and h in 1..8192 and w * h <= 16_777_216

  defp frame_dimensions?(_, _), do: false

  defp image_part?([
         %{key: "frame", media: "image/png", fidelity: "bytes", bytes: bytes, extent: nil} = p
       ]),
       do:
         map_size(p) == 5 and is_binary(bytes) and byte_size(bytes) in 8..245_760 and
           match?(<<137, 80, 78, 71, 13, 10, 26, 10, _::binary>>, bytes)

  defp image_part?(_), do: false

  defp fields?(fields, required, optional) when is_map(fields) do
    allowed = Map.merge(required, optional)

    Enum.all?(Map.keys(required), &Map.has_key?(fields, &1)) and
      Enum.all?(fields, fn {k, v} -> value?(allowed[k], v) end)
  end

  defp fields?(_, _, _), do: false
  defp value?({:enum, allowed}, value), do: value in allowed
  defp value?(:integer, value), do: is_integer(value) and value in -2_147_483_648..2_147_483_647

  defp value?(:nonnegative, value),
    do: is_integer(value) and value in 0..9_223_372_036_854_775_807

  defp value?(:positive, value), do: value?(:nonnegative, value) and value > 0
  defp value?(:u16, value), do: is_integer(value) and value in 0..65_535

  defp value?(:id, value),
    do:
      is_binary(value) and byte_size(value) in 1..255 and String.valid?(value) and
        not String.contains?(value, <<0>>)

  defp value?(:text, value),
    do:
      is_binary(value) and byte_size(value) <= 4096 and String.valid?(value) and
        not String.contains?(value, <<0>>)

  defp value?(:url, value) when is_binary(value) and byte_size(value) <= 2048 do
    case URI.new(value) do
      {:ok, %URI{scheme: scheme, host: host, userinfo: nil}}
      when scheme in ["http", "https"] and is_binary(host) ->
        true

      _ ->
        false
    end
  end

  defp value?(_, _), do: false
end
