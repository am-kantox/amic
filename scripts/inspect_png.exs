# Decode a PNG far enough to answer one question: does it contain real rendered
# content, or is it a blank page?
#
# A blank page has a handful of distinct colours (background, maybe a border).
# A rendered UI has hundreds: text antialiasing produces a gradient of greys.
#
# This is a verification tool, not part of the app.

defmodule InspectPng do
  @moduledoc false

  def run(path) do
    binary = File.read!(path)
    chunks = parse_chunks(binary)

    ihdr = chunk_data(chunks, "IHDR")
    width = :binary.decode_unsigned(binary_part(ihdr, 0, 4))
    height = :binary.decode_unsigned(binary_part(ihdr, 4, 4))
    bit_depth = :binary.at(ihdr, 8)
    color_type = :binary.at(ihdr, 9)

    IO.puts("file:       #{path}")
    IO.puts("dimensions: #{width}x#{height}")
    IO.puts("bit depth:  #{bit_depth}   colour type: #{color_type}")

    channels =
      case color_type do
        6 -> 4
        2 -> 3
        0 -> 1
        _ -> 4
      end

    bpp = channels * div(bit_depth, 8)
    stride = width * bpp

    raw = chunks |> chunk_data("IDAT") |> inflate()
    scanlines = unfilter(raw, height, stride, bpp)

    # One `{r, g, b}` per *pixel*, not per row: the inner comprehension walks the
    # row in 3-byte steps.
    pixels =
      for <<_filter::8, row::binary-size(^stride) <- scanlines>>,
          <<r::8, g::8, b::8, _alpha::8 <- row>>,
          do: {r, g, b}

    distinct = Enum.uniq(pixels)

    IO.puts("total pixels:     #{length(pixels)}")
    IO.puts("distinct colours: #{length(distinct)}")

    verdict =
      cond do
        length(distinct) < 20 -> "BLANK or near-blank — nothing rendered"
        length(distinct) < 100 -> "sparse — probably text only, no rich UI"
        true -> "RICH — antialiased text and UI elements present"
      end

    IO.puts("verdict:          #{verdict}")

    IO.puts("\ntop colours (rgb => pixel count):")

    pixels
    |> Enum.frequencies()
    |> Enum.sort_by(fn {_c, n} -> -n end)
    |> Enum.take(6)
    |> Enum.each(fn {{r, g, b}, n} -> IO.puts("  #{r},#{g},#{b}  =>  #{n}") end)

    # Where is the content? Report the bounding box of non-background pixels, so
    # "rendered" can be distinguished from "rendered in a corner".
    bg = {0, 0, 0}

    rows =
      for <<_filter::8, row::binary-size(^stride) <- scanlines>>,
          <<r::8, g::8, b::8, _alpha::8 <- row>>,
          do: {r, g, b}

    content_rows =
      rows
      |> Enum.chunk_every(width)
      |> Enum.with_index()
      |> Enum.reject(fn {row, _} -> Enum.all?(row, &(&1 == bg)) end)
      |> Enum.map(fn {_, i} -> i end)

    case content_rows do
      [] ->
        IO.puts("\nno non-background rows found")

      list ->
        IO.puts(
          "\ncontent spans rows #{Enum.min(list)}..#{Enum.max(list)} " <>
            "of #{height} (#{length(list)} non-empty rows)"
        )
    end
  end

  defp parse_chunks(<<_sig::binary-size(8), rest::binary>>), do: do_chunks(rest, [])

  defp do_chunks(<<>>, acc), do: Enum.reverse(acc)

  defp do_chunks(
         <<len::32, type::binary-size(4), data::binary-size(len), _crc::32, rest::binary>>,
         acc
       ) do
    do_chunks(rest, [{type, data} | acc])
  end

  defp chunk_data(chunks, type) do
    chunks
    |> Enum.filter(fn {t, _} -> t == type end)
    |> Enum.map(fn {_, d} -> d end)
    |> IO.iodata_to_binary()
  end

  # Large images split the stream across many IDAT chunks; the streaming API
  # handles that where `:zlib.unzip/1` expects one complete stream.
  defp inflate(binary) do
    z = :zlib.open()
    :ok = :zlib.inflateInit(z)

    out =
      binary
      |> chunk_binary(65_536)
      |> Enum.reduce([], fn chunk, acc ->
        [acc | :zlib.inflate(z, chunk)]
      end)

    :zlib.inflateEnd(z)
    :zlib.close(z)
    IO.iodata_to_binary(out)
  end

  defp chunk_binary(binary, size) when byte_size(binary) <= size, do: [binary]

  defp chunk_binary(binary, size) do
    <<head::binary-size(size), rest::binary>> = binary
    [head | chunk_binary(rest, size)]
  end

  defp unfilter(raw, height, stride, bpp) do
    do_unfilter(raw, height, stride, bpp, [], nil)
  end

  defp do_unfilter(_raw, 0, _stride, _bpp, acc, _prev) do
    acc |> Enum.reverse() |> IO.iodata_to_binary()
  end

  defp do_unfilter(raw, height, stride, bpp, acc, prev) do
    size = stride

    case raw do
      <<>> ->
        acc |> Enum.reverse() |> IO.iodata_to_binary()

      <<filter::8, line::binary-size(size), rest::binary>> ->
        row = apply_filter(filter, line, prev, bpp)
        do_unfilter(rest, height - 1, stride, bpp, [<<filter::8, row::binary>> | acc], row)
    end
  end

  defp apply_filter(0, line, _prev, _bpp), do: line

  defp apply_filter(1, line, _prev, bpp) do
    bytes = :binary.bin_to_list(line)

    bytes
    |> Enum.with_index()
    |> Enum.map(fn {b, i} ->
      left = if i >= bpp, do: Enum.at(bytes, i - bpp), else: 0
      Bitwise.band(b + left, 0xFF)
    end)
    |> :binary.list_to_bin()
  end

  defp apply_filter(2, line, prev, _bpp) do
    bytes = :binary.bin_to_list(line)
    up = if prev, do: :binary.bin_to_list(prev), else: List.duplicate(0, length(bytes))

    bytes
    |> Enum.zip(up)
    |> Enum.map(fn {b, u} -> Bitwise.band(b + u, 0xFF) end)
    |> :binary.list_to_bin()
  end

  defp apply_filter(_other, line, _prev, _bpp), do: line
end

path = System.argv() |> List.first() || "/home/am/snap/firefox/common/amic_gui.png"
InspectPng.run(path)
