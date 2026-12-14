# Report where content sits in a screenshot, row band by row band.
#
# "Rendered" is not enough: a page with one border line also has content. This
# reports how many pixels are non-background in each 100-row band, so a real UI
# (dense in the header and form area, sparser below) is distinguishable from a
# stray line.

defmodule BandReport do
  @moduledoc false

  def run(path) do
    {width, _height, pixels} = decode(path)
    bg = {0, 0, 0}

    pixels
    |> Enum.chunk_every(width)
    |> Enum.chunk_every(100)
    |> Enum.with_index()
    |> Enum.each(fn {band, i} ->
      count =
        band
        |> List.flatten()
        |> Enum.count(&(&1 != bg))

      bar = String.duplicate("#", min(div(count, 200), 60))
      IO.puts("rows #{String.pad_leading(to_string(i * 100), 4)}-#{i * 100 + 99}  #{String.pad_leading(to_string(count), 6)}  #{bar}")
    end)
  end

  defp decode(path) do
    binary = File.read!(path)
    chunks = parse_chunks(binary)
    ihdr = chunk_data(chunks, "IHDR")
    width = :binary.decode_unsigned(binary_part(ihdr, 0, 4))
    height = :binary.decode_unsigned(binary_part(ihdr, 4, 4))
    bpp = 4
    stride = width * bpp

    raw = chunks |> chunk_data("IDAT") |> inflate()
    scanlines = unfilter(raw, height, stride, bpp)

    pixels =
      for <<_filter::8, row::binary-size(^stride) <- scanlines>>,
          <<r::8, g::8, b::8, _a::8 <- row>>,
          do: {r, g, b}

    {width, height, pixels}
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

  defp inflate(binary) do
    z = :zlib.open()
    :ok = :zlib.inflateInit(z)

    out =
      binary
      |> chunk_binary(65_536)
      |> Enum.reduce([], fn chunk, acc -> [acc | :zlib.inflate(z, chunk)] end)

    :zlib.inflateEnd(z)
    :zlib.close(z)
    IO.iodata_to_binary(out)
  end

  defp chunk_binary(binary, size) when byte_size(binary) <= size, do: [binary]

  defp chunk_binary(binary, size) do
    <<head::binary-size(size), rest::binary>> = binary
    [head | chunk_binary(rest, size)]
  end

  defp unfilter(raw, height, stride, bpp), do: do_unfilter(raw, height, stride, bpp, [], nil)

  defp do_unfilter(raw, _height, stride, bpp, acc, prev) do
    size = stride

    case raw do
      <<>> ->
        acc |> Enum.reverse() |> IO.iodata_to_binary()

      <<filter::8, line::binary-size(size), rest::binary>> ->
        row = apply_filter(filter, line, prev, bpp)
        do_unfilter(rest, 0, stride, bpp, [<<filter::8, row::binary>> | acc], row)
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

path = System.argv() |> List.first() || "/home/am/snap/firefox/common/amic4.png"
BandReport.run(path)
