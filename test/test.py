# SPDX-License-Identifier: Apache-2.0
# Sends drawings through the serial pins and checks the answers of the chip.
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge

# (threshold setting, leak setting, 7 rows of 5 pixels, expected answer; 10 = none)
# The expected answers come from the bit-exact Python model of the network.
VECTORS = [
    (1, 2, '01110 10001 10001 10001 10001 10001 01110', 0),
    (1, 2, '00100 01100 00100 00100 00100 00100 01110', 1),
    (1, 2, '01110 10001 00001 00010 00100 01000 11111', 2),
    (1, 2, '11111 00010 00100 00010 00001 10001 01110', 3),
    (1, 2, '00010 00110 01010 10010 11111 00010 00010', 4),
    (1, 2, '11111 10000 11110 00001 00001 10001 01110', 5),
    (1, 2, '00110 01000 10000 11110 10001 10001 01110', 6),
    (1, 2, '11111 00001 00010 00100 01000 01000 01000', 7),
    (1, 2, '01110 10001 10001 01110 10001 10001 01110', 8),
    (1, 2, '01110 10001 10001 01111 00001 00010 01100', 9),
    (1, 2, '00000 00000 00000 00000 00000 00000 00000', 10),
    (3, 3, '11111 00010 00100 00010 00001 10001 01110', 10),
    (0, 0, '00100 01010 01010 00100 01010 01010 00100', 8),
    (1, 2, '10000 10010 10010 11111 00010 00010 00010', 4),
]

SER_CLK, SER_DATA, FAST = 1, 2, 4  # ui_in bits 0, 1, 2


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 40, unit="ns").start())
    dut.ena.value = 1
    dut.ui_in.value = FAST
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def send(dut, bits):
    for bit in bits:
        data = FAST | (SER_DATA if bit == "1" else 0)
        dut.ui_in.value = data
        await ClockCycles(dut.clk, 3, FallingEdge)
        dut.ui_in.value = data | SER_CLK
        await ClockCycles(dut.clk, 3, FallingEdge)
    dut.ui_in.value = FAST


async def next_answer(dut):
    """Wait until uio[4] flips, then return uio[3:0]."""
    old = int(dut.uio_out.value) & 16
    for _ in range(8000):
        await FallingEdge(dut.clk)
        value = int(dut.uio_out.value)
        if (value & 16) != old:
            return value & 15
    raise AssertionError("no new answer within 8000 clocks")


@cocotb.test()
async def test_digits(dut):
    await start(dut)
    assert int(dut.uio_oe.value) == 0b10011111
    for threshold, leak, rows, expected in VECTORS:
        await send(dut, f"{threshold:02b}{leak:02b}00" + rows.replace(" ", ""))
        await next_answer(dut)  # this window may have started before the last bit
        answer = await next_answer(dut)
        dut._log.info(f"threshold {threshold} leak {leak} drawing {rows}: {answer}")
        assert answer == expected, f"got {answer}, expected {expected}"


@cocotb.test()
async def test_hsync(dut):
    """One VGA line must be 800 clocks, with a 96-clock sync pulse (active low)."""
    await start(dut)
    await ClockCycles(dut.clk, 900, FallingEdge)
    levels = []
    for _ in range(1600):
        await FallingEdge(dut.clk)
        levels.append(str(dut.uo_out.value)[0])
    assert levels[:800] == levels[800:]
    assert levels[:800].count(min(levels, key=levels.count)) == 96
