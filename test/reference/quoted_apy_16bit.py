"""Run with python3 -B test/reference/quoted_apy_16bit.py from the protocol root."""

from decimal import Decimal, localcontext

from quoted_apy import RAY, YEAR, RATE_SCALE, SCHEDULES, ending_index


BPS = 10_000
MAX_CODE = 65_535
NOMINAL_SCALES = (10_000, 50_000, MAX_CODE, 1_000_000)


def encodings(quote_bps, log_quote, maximum_apy):
    for scale in NOMINAL_SCALES:
        code = int(log_quote * scale)
        yield f"nominal 1/{scale}", code, code * RAY // scale

    # These two alternatives require deriving the nominal coefficient from APY.
    # Decimal.ln gives their ideal decoder, not a proposed Solidity implementation.
    code = int(Decimal(quote_bps) * MAX_CODE / (BPS * maximum_apy))
    decoded_apy = maximum_apy * code / MAX_CODE
    yield "uniform APY grid", code, int((1 + decoded_apy).ln() * RAY)
    yield "whole-bp APY input", quote_bps, int(log_quote * RAY)


def worst_between_quotes(scale):
    # Every quote from exp(code/scale) up to the next threshold uses this code.
    # The largest shortfall is approached just below that next threshold.
    worst = Decimal(0)
    threshold = Decimal(1)
    for code in range(scale + 1):
        rate_ray = code * RAY // scale
        indices = [ending_index(rate_ray, times) for times in SCHEDULES]
        assert max(indices) <= threshold, (scale, code)
        threshold = (Decimal(min(code + 1, scale)) / scale).exp()
        worst = max(worst, (threshold - min(indices)) * BPS)
    return worst


def main():
    with localcontext() as ctx:
        ctx.prec = 70
        maximum_apy = Decimal(1).exp() - 1
        max_quote_bps = int(maximum_apy * BPS)
        worst = {}
        misses = {}
        max_math_error = {}
        examples = {}

        for quote_bps in range(max_quote_bps + 1):
            quote = 1 + Decimal(quote_bps) / BPS
            log_quote = quote.ln()
            for name, code, rate_ray in encodings(quote_bps, log_quote, maximum_apy):
                if name != "nominal 1/1000000":
                    assert 0 <= code <= MAX_CODE
                exact_index = (Decimal(rate_ray) / RAY).exp()
                indices = [ending_index(rate_ray, times) for times in SCHEDULES]
                assert max(indices) <= exact_index <= quote, (name, quote_bps, code)
                shortfall = (quote - min(indices)) * BPS
                worst[name] = max(worst.get(name, (Decimal(0), 0)), (shortfall, quote_bps))
                misses[name] = misses.get(name, 0) + int(shortfall > 1)
                math_error = (exact_index - min(indices)) * BPS
                max_math_error[name] = max(max_math_error.get(name, Decimal(0)), math_error)
                if quote_bps in (850, 1000, 1002):
                    examples[name, quote_bps] = code, (min(indices) - 1) * 100

        print(f"{max_quote_bps + 1:,} whole-bp APY quotes per encoding, {len(SCHEDULES)} schedules")
        print("encoding | worst shortfall (bp) | quote (%) | quotes over 1 bp | max accrual error (bp)")
        for name, (shortfall, quote_bps) in worst.items():
            print(f"{name} | {shortfall:.9f} | {quote_bps / 100:.2f} | {misses[name]} | {max_math_error[name]:.9f}")
        assert misses["nominal 1/10000"] > 0
        assert all(count == 0 for name, count in misses.items() if name != "nominal 1/10000")

        print("\nUniform nominal quantization, largest gap for *any* APY with 0–100% nominal:")
        for scale in NOMINAL_SCALES:
            top_gap = (1 + maximum_apy) * (1 - (-Decimal(1) / scale).exp()) * BPS
            print(f"1/{scale}: {top_gap:.9f} bp")
        print(f"Uniform APY grid, endpoints included: {maximum_apy * BPS / MAX_CODE:.9f} bp")
        print("\nEvery input interval, including accrual rounding, for both one-year schedules:")
        for scale in (10_000, 50_000, MAX_CODE):
            limit = worst_between_quotes(scale)
            print(f"nominal 1/{scale}: {limit:.9f} bp")
            assert (limit <= 1) == (scale != 10_000)
            if scale == RATE_SCALE:
                assert limit < Decimal("0.544")

        worst_annualized = Decimal(0)
        for scale in (50_000, MAX_CODE):
            for quote_bps in (1, 850, 1_000, 1_002, 10_000, max_quote_bps):
                quote = 1 + Decimal(quote_bps) / BPS
                rate_ray = int(quote.ln() * scale) * RAY // scale
                for elapsed in (1, 60, 86_400, 30 * 86_400, YEAR, 4 * YEAR, 10 * YEAR):
                    irregular = sorted({max(1, elapsed // 13), max(1, 5 * elapsed // 7), elapsed})
                    for times in ((elapsed,), irregular):
                        annual = (ending_index(rate_ray, times).ln() * YEAR / elapsed).exp()
                        shortfall = (quote - annual) * BPS
                        assert 0 <= shortfall <= 1, (scale, quote_bps, elapsed, times, shortfall)
                        worst_annualized = max(worst_annualized, shortfall)
        print(f"One second through ten years, worst sampled annualized shortfall: {worst_annualized:.9f} bp")

        print("\nquote (%) | encoding | stored value | lower of the two modeled APYs (%)")
        for (name, quote_bps), (code, pct) in examples.items():
            print(f"{quote_bps / 100:.2f} | {name} | {code} | {pct:.9f}")


if __name__ == "__main__":
    main()
