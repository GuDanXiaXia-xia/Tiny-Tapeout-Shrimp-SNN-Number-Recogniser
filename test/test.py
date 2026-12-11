# SPDX-License-Identifier: Apache-2.0
# Sends drawings to the chip through the serial pins (fast mode) and compares its
# answers with a Python model of the CNN. The model reads the trained weights from
# src/project.v.
import re
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge

NO_ANSWER = 10

# Three digits from the MNIST test set, scaled to 12x12 (# = ink)
DIGITS = {
    3: ["............", "..###.......", "..####......", ".##..##.....", "..#...##....", "..#######...",
        ".....#####..", ".........##.", "...##.....#.", "....#######.", "......####..", "............"],
    7: ["............", "............", "..##........", ".########...", ".......###..", "........##..",
        "........#...", ".......##...", "......##....", "......##....", ".....##.....", "............"],
    0: ["............", ".....##.....", ".....##.....", "....#####...", "...###..##..", "...##...##..",
        "...#....##..", "..##...###..", "..##.####...", "...######...", "....###.....", "............"],
}


def signed(bits):
    return int(bits, 2) - (1 << len(bits)) * int(bits[0])


def load_network():
    text = (Path(__file__).resolve().parent.parent / "src" / "project.v").read_text()
    filters = []
    for planes in re.findall(r"\d+: \{k_fours, k_twos, k_ones, threshold\} = \{16'b([01]+), 16'b([01]+), 16'b([01]+), 3'd(\d)\};", text):
        fours, twos, ones = (int(p, 2) for p in planes[:3])
        weights = [((ones >> i) & 1) + 2 * ((twos >> i) & 1) - 4 * ((fours >> i) & 1) for i in range(16)]
        filters.append((weights, int(planes[3])))
    out = {}
    for f, ry, rx, twos, ones in re.findall(r"\{5'd(\d+), 2'd(\d), 2'd(\d)\}: \{w_twos, w_ones\} = \{10'b([01]+), 10'b([01]+)\};", text):
        out[int(f), int(ry), int(rx)] = [signed(twos[9 - c] + ones[9 - c]) for c in range(10)]
    bias = [signed(b) for b in re.findall(r"\d: bias = 6'b([01]+);", text)]
    assert len(filters) == 20 and len(out) > 100 and len(bias) == 10
    return filters, out, bias


FILTERS, OUT, BIAS = load_network()


def model(image):
    """image: 12 strings of 12 characters. Returns the answer of the chip."""
    pixels = [[ch == "#" for ch in row] for row in image]
    if not any(map(any, pixels)):
        return NO_ANSWER
    score = list(BIAS)
    for f, (weights, threshold) in enumerate(FILTERS):
        for y in range(9):
            for x in range(9):
                total = sum(weights[4 * i + j] for i in range(4) for j in range(4) if pixels[y + i][x + j])
                if total >= threshold:
                    for c, w in enumerate(OUT.get((f, y // 3, x // 3), [0] * 10)):
                        score[c] += w
    return score.index(max(score))


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 40, unit="ns").start())
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def next_answer(dut):
    """Wait for two new answers (the first may have started before the last pixel)."""
    for _ in range(2):
        flip = (int(dut.uio_out.value) >> 4) & 1
        for _ in range(40):
            await ClockCycles(dut.clk, 1000, FallingEdge)
            if (int(dut.uio_out.value) >> 4) & 1 != flip:
                break
        else:
            raise AssertionError("no new answer")
    return int(dut.uio_out.value) & 15


@cocotb.test()
async def test_digits(dut):
    await start(dut)
    assert int(dut.uio_oe.value) == 0b00011111
    dut.ui_in.value = 4  # fast mode: start the next inference at once
    assert await next_answer(dut) == NO_ANSWER  # empty drawing after reset
    for digit, image in DIGITS.items():
        for row in image:
            for ch in row:  # data on ui[1], rising edge on ui[0]
                data = 2 if ch == "#" else 0
                dut.ui_in.value = 4 | data
                await ClockCycles(dut.clk, 160, FallingEdge)
                dut.ui_in.value = 4 | data | 1
                await ClockCycles(dut.clk, 160, FallingEdge)
        answer = await next_answer(dut)
        dut._log.info(f"drew a {digit}: chip says {answer}, model says {model(image)}")
        assert answer == model(image) == digit


@cocotb.test()
async def test_hsync(dut):
    """One VGA line must be 800 clocks, with a 96-clock sync pulse (active low)."""
    await start(dut)
    await ClockCycles(dut.clk, 900, FallingEdge)
    levels = []
    for _ in range(1600):
        await FallingEdge(dut.clk)
        levels.append(int(str(dut.uo_out.value)[0]))
    assert levels[:800] == levels[800:]
    assert levels[:800].count(0) == 96
