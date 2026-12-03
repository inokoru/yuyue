"""Generate the Kokoro graph patch from the shipped model.

uv run --with onnx python scripts/voice-lab/build_kokoro_patch.py \
    models/kokoro-v1_1-1/model.int8.onnx core/yuyue-core/data/kokoro-conv.patch
"""

import argparse
from collections import defaultdict
import hashlib
from pathlib import Path
import struct

import numpy as np
import onnx
from onnx import TensorProto, helper, numpy_helper


def read_varint(data, start):
    value = 0
    for shift in range(0, 70, 7):
        byte = data[start]
        start += 1
        value |= (byte & 127) << shift
        if byte < 128:
            return value, start
    raise ValueError("Invalid protobuf varint")


def varint(value):
    encoded = bytearray()
    while value >= 128:
        encoded.append((value & 127) | 128)
        value >>= 7
    encoded.append(value)
    return bytes(encoded)


def fields(data, start, end):
    while start < end:
        tag, payload = read_varint(data, start)
        wire = tag & 7
        if wire == 2:
            length, payload = read_varint(data, payload)
            next_field = payload + length
        elif wire == 0:
            _, next_field = read_varint(data, payload)
        elif wire in (1, 5):
            next_field = payload + (8 if wire == 1 else 4)
        else:
            raise ValueError(f"Unsupported protobuf wire type {wire}")
        if next_field > end:
            raise ValueError("Truncated protobuf field")
        yield tag >> 3, start, payload, next_field
        start = next_field


def message_field(number, message):
    data = message.SerializeToString()
    return varint((number << 3) | 2) + varint(len(data)) + data


def convolution_replacements(graph):
    initializers = {tensor.name: tensor for tensor in graph.initializer}
    producers = {output: node for node in graph.node for output in node.output}
    consumers = defaultdict(list)
    for node in graph.node:
        for value in node.input:
            consumers[value].append(node)
    unity = "yuyue_kokoro_conv_scale"
    if unity in initializers or unity in producers:
        raise ValueError(f"Duplicate scale name {unity}")
    rewritten = {}
    for conv in graph.node:
        if conv.op_type != "ConvInteger" or not conv.name.startswith("/decoder/generator/"):
            continue
        x, weight, zero_x, zero_weight = conv.input
        quantizer = producers[x]
        if quantizer.op_type != "DynamicQuantizeLinear" or quantizer.output[2] != zero_x:
            raise ValueError(f"Unexpected input quantization for {conv.name}")
        cast_users = consumers[conv.output[0]]
        if not cast_users or any(
            node.op_type != "Cast" or not any(attr.name == "to" and attr.i == TensorProto.FLOAT for attr in node.attribute)
            for node in cast_users
        ):
            raise ValueError(f"Unexpected output consumers for {conv.name}")
        weights = numpy_helper.to_array(initializers[weight])
        zero = numpy_helper.to_array(initializers[zero_weight])
        if weights.dtype != np.uint8 or zero.dtype != np.uint8 or zero.ndim != 0:
            raise ValueError(f"Unexpected weight quantization for {conv.name}")

        # With unit scales, the operands are still exact centered integers. Even the
        # largest possible partial sum must fit exactly in float32 before using Conv.
        centered = np.abs(weights.astype(np.int64) - int(zero))
        if 255 * centered.reshape(weights.shape[0], -1).sum(axis=1).max() > 2**24:
            continue
        x_float = conv.name + "_input_float"
        weight_float = conv.name + "_weight_float"
        float_conv = helper.make_node("Conv", [x_float, weight_float], conv.output, name=conv.name)
        float_conv.attribute.extend(conv.attribute)
        rewritten[conv.name] = [
            helper.make_node("DequantizeLinear", [x, unity, zero_x], [x_float], name=x_float),
            helper.make_node("DequantizeLinear", [weight, unity, zero_weight], [weight_float], name=weight_float),
            float_conv,
        ]
    if not rewritten:
        raise ValueError("No safe Kokoro vocoder convolutions found")
    return rewritten, helper.make_tensor(unity, TensorProto.FLOAT, [], [1.0])


def build_patch(source):
    model = onnx.load_model_from_string(source)
    # ModelProto.graph = 7. GraphProto.node = 1 and initializer = 5.
    (_, graph_start, graph_payload, graph_end), = (
        field for field in fields(source, 0, len(source)) if field[0] == 7
    )
    nodes = (field for field in fields(source, graph_payload, graph_end) if field[0] == 1)
    replacements, scale = convolution_replacements(model.graph)
    edits = []
    for node, (_, start, _, end) in zip(model.graph.node, nodes, strict=True):
        if node.name in replacements:
            data = b"".join(message_field(1, n) for n in replacements[node.name])
            edits.append((start, end - start, data))
    edits.append((graph_end, 0, message_field(5, scale)))
    graph_size = graph_end - graph_payload + sum(len(data) - size for _, size, data in edits)
    edits.insert(0, (graph_start, graph_payload - graph_start, varint((7 << 3) | 2) + varint(graph_size)))

    output = hashlib.sha256()
    records = bytearray()
    position = 0
    view = memoryview(source)
    for offset, size, data in edits:
        output.update(view[position:offset])
        output.update(data)
        records.extend(struct.pack("<III", offset, size, len(data)))
        records.extend(data)
        position = offset + size
    output.update(view[position:])
    print(f"Patched {len(replacements)} convolutions")
    return hashlib.sha256(source).digest() + output.digest() + records


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", type=Path)
    parser.add_argument("patch", type=Path)
    args = parser.parse_args()
    args.patch.parent.mkdir(parents=True, exist_ok=True)
    args.patch.write_bytes(build_patch(args.model.read_bytes()))
    print(f"Wrote {args.patch} ({args.patch.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
