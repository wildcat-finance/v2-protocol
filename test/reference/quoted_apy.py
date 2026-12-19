"""Compare the v2.5.11 integer index with a high-precision borrower APY quote.

Run with python3 test/reference/quoted_apy.py. Only the standard library is used.
"""

from decimal import Decimal, localcontext


RAY = 10**27
RATE_SCALE = 50_000
YEAR = 365 * 86_400
SCHEDULES = ((YEAR,), (1, 128_766, 7_624_916, 29_624_916, YEAR))


def multiplier(x):
    if x <= RAY // 256:
        square = x * x // RAY
        return RAY + x // 2 + square // 6 + square * x // (24 * RAY)
    half = x // 2
    m = multiplier(half)
    return m + m * (half * m // RAY) // (2 * RAY)


def ending_index(rate_ray, checkpoints):
    index = RAY
    start = 0
    for end in checkpoints:
        x = rate_ray * (end - start) // YEAR
        growth = x * multiplier(x) // RAY
        index += index * growth // RAY
        start = end
    return Decimal(index) / RAY


def check_quotes():
    with localcontext() as ctx:
        ctx.prec = 60
        max_quote_bips = int((Decimal(1).exp() - 1) * 10_000)
        worst = Decimal(0)
        for quote_bips in range(max_quote_bips + 1):
            quote = 1 + Decimal(quote_bips) / 10_000
            rate = int(quote.ln() * RATE_SCALE)
            exact = (Decimal(rate) / RATE_SCALE).exp()
            for schedule in SCHEDULES:
                index = ending_index(rate * RAY // RATE_SCALE, schedule)
                shortfall = (quote - index) * 10_000
                assert index <= exact <= quote, (quote_bips, rate, schedule)
                assert shortfall <= 1, (quote_bips, rate, schedule, shortfall)
                worst = max(worst, shortfall)
        print(f"{max_quote_bips + 1:,} one-year quotes, worst shortfall {worst:.9f} bp")

        worst = Decimal(0)
        for quote_bips in (1, 850, 1_000, 1_002, 10_000, max_quote_bips):
            quote = 1 + Decimal(quote_bips) / 10_000
            rate = int(quote.ln() * RATE_SCALE)
            for elapsed in (1, 60, 86_400, 30 * 86_400, YEAR, 4 * YEAR, 10 * YEAR):
                irregular = sorted({max(1, elapsed // 13), max(1, 5 * elapsed // 7), elapsed})
                for schedule in ((elapsed,), irregular):
                    index = ending_index(rate * RAY // RATE_SCALE, schedule)
                    annual = (index.ln() * YEAR / elapsed).exp()
                    shortfall = (quote - annual) * 10_000
                    assert 0 <= shortfall <= 1, (quote_bips, elapsed, schedule, shortfall)
                    worst = max(worst, shortfall)
        print(f"One second through ten years, worst sampled annualized shortfall {worst:.9f} bp")


if __name__ == "__main__":
    check_quotes()
