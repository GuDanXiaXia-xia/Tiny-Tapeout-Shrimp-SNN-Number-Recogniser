# SPDX-License-Identifier: Apache-2.0
# Sends drawings through the serial pins and checks the answers of the chip.
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge

# (threshold setting, leak setting, 8 rows of 8 pixels, expected answer; 10 = none)
# The expected answers come from the bit-exact Python model of the network,
# which matched the chip on all 10,000 MNIST test digits in simulation.
VECTORS = [
    (2, 2, '00111000 01000100 01000100 01000100 01000100 01000100 00111000 00000000', 0),   # example 0
    (2, 2, '01111100 00001000 00010000 00001000 00000100 01000100 00111000 00000000', 3),   # example 3
    (2, 2, '01111100 00000100 00001000 00010000 00100000 00100000 00100000 00000000', 7),   # example 7
    (2, 2, '00111000 01000100 01000100 00111000 01000100 01000100 00111000 00000000', 8),   # example 8
    (2, 2, '00000000 00000000 00000000 00000000 00000000 00000000 00000000 00000000', 10),  # blank
    (2, 2, '00000000 00000000 00111110 00000100 00000100 00001000 00011000 00000000', 7),   # MNIST test 0
    (2, 2, '00000000 00101000 00001000 00010000 00110000 00100000 00111110 00000000', 2),   # MNIST test 1
    (2, 2, '00000000 00000000 00001000 00001000 00001000 00010000 00010000 00000000', 1),   # MNIST test 2
    (3, 3, '01111100 01000000 01111000 00000100 00000100 01000100 00111000 00000000', 5),   # example 5, highest threshold and leak
    (0, 0, '00000000 00011000 00111100 00110110 00100110 00101100 00111100 00000000', 0),   # MNIST test 3, lowest threshold and leak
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
    """Wait until uio[4] flips, then return uio[3:0]. One answer takes about 25,000 clocks."""
    old = int(dut.uio_out.value) & 16
    for _ in range(300):
        await ClockCycles(dut.clk, 100, FallingEdge)
        value = int(dut.uio_out.value)
        if (value & 16) != old:
            return value & 15
    raise AssertionError("no new answer within 30000 clocks")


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
