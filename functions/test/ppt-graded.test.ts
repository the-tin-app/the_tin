import { describe, it, expect } from "vitest";
import fs from "node:fs";
import path from "node:path";
import { parseLatestGraded, detectGradedHistoryMode, parseGradedHistory, parseGradedSales, parseGradedPrices } from "../src/pipeline/ppt-graded";
import { parseWeeklyHistory } from "../src/pipeline/ppt-history";

// Real PPT shapes (confirmed by the live-captured fixture, see ppt-enrichment-sample.json).
const salesByGradeOnly = {
  salesByGrade: {
    psa9: { count: 1, averagePrice: 120, medianPrice: 118 },
    psa10: { count: 14, averagePrice: 400, medianPrice: 420, smartMarketPrice: { price: 450, confidence: "high" } },
  },
};
const withTimeseries = {
  salesByGrade: salesByGradeOnly.salesByGrade,
  priceHistory: {
    psa10: { "2026-04-20": { average: 39.99, count: 1 } },
    psa9: {},
  },
};

describe("graded parsers", () => {
  it("parseLatestGraded prefers smartMarketPrice.price, then medianPrice, then averagePrice", () => {
    expect(parseLatestGraded(withTimeseries)).toEqual({ psa9: 118, psa10: 450 }); // psa9 has no smartMarketPrice → falls back to medianPrice (118)
  });

  it("parseLatestGraded returns {} when salesByGrade is missing/not an object", () => {
    expect(parseLatestGraded({})).toEqual({});
    expect(parseLatestGraded({ salesByGrade: "nope" })).toEqual({});
  });

  it("detects latest-only vs timeseries from ebay.priceHistory", () => {
    expect(detectGradedHistoryMode(salesByGradeOnly)).toBe("latest-only");
    expect(detectGradedHistoryMode(withTimeseries)).toBe("timeseries");
    expect(detectGradedHistoryMode({ priceHistory: { psa10: { "2026-04-20": { average: 39.99 } } } })).toBe("timeseries");
  });

  it("parseGradedHistory flattens ebay.priceHistory[grade][date].average", () => {
    expect(parseGradedHistory(salesByGradeOnly)).toEqual([]);
    expect(parseGradedHistory(withTimeseries)).toEqual([
      { grade: "psa10", date: "2026-04-20", usd: 39.99 },
    ]);
  });

  it("parseGradedSales captures count + smartMarketPrice confidence per grade, verbatim keys", () => {
    expect(parseGradedSales(salesByGradeOnly)).toEqual([
      { grade: "psa9", salesCount: 1, confidence: null },
      { grade: "psa10", salesCount: 14, confidence: "high" },
    ]);
  });

  it("parseGradedSales tolerates garbage and drops zero/absent counts", () => {
    expect(parseGradedSales(null)).toEqual([]);
    expect(parseGradedSales({})).toEqual([]);
    expect(parseGradedSales({ salesByGrade: "nope" })).toEqual([]);
    expect(parseGradedSales({ salesByGrade: { psa10: { count: 0, medianPrice: 5 }, psa9: { medianPrice: 5 } } })).toEqual([]);
  });

  it("tolerates garbage", () => {
    expect(parseLatestGraded(null)).toEqual({});
    expect(parseLatestGraded(undefined)).toEqual({});
    expect(parseGradedHistory(undefined)).toEqual([]);
    expect(parseGradedHistory("nope")).toEqual([]);
    expect(detectGradedHistoryMode({})).toBe("latest-only");
    expect(detectGradedHistoryMode(null)).toBe("latest-only");
  });
});

describe("fixture-driven: real captured PPT enrichment sample", () => {
  const fixture = JSON.parse(
    fs.readFileSync(path.join(__dirname, "fixtures", "ppt-enrichment-sample.json"), "utf8"),
  );
  const cardA = fixture.data[0]; // "Metal Energy (Secret)" — has salesByGrade + ebay.priceHistory + raw conditions history
  const cardB = fixture.data[1]; // "Treasure Energy" — raw history only, no ebay

  it("cardA: parseLatestGraded picks psa10 via smartMarketPrice.price", () => {
    const latest = parseLatestGraded(cardA.ebay);
    expect(latest.psa10).toBeCloseTo(44.62, 2);
    expect(latest.psa9).toBeCloseTo(8.5, 2);
  });

  it("cardA: detectGradedHistoryMode is timeseries and parseGradedHistory is non-empty", () => {
    expect(detectGradedHistoryMode(cardA.ebay)).toBe("timeseries");
    const hist = parseGradedHistory(cardA.ebay);
    expect(hist.length).toBeGreaterThan(0);
    expect(hist.some((p) => p.grade === "psa10")).toBe(true);
  });

  it("cardA: parseWeeklyHistory on raw priceHistory (nested conditions shape) is non-empty", () => {
    expect(parseWeeklyHistory(cardA.priceHistory).length).toBeGreaterThan(0);
  });

  it("cardB: no ebay → empty graded results, but raw history still parses", () => {
    expect(parseLatestGraded(cardB.ebay)).toEqual({});
    expect(parseGradedHistory(cardB.ebay)).toEqual([]);
    expect(detectGradedHistoryMode(cardB.ebay)).toBe("latest-only");
    expect(parseWeeklyHistory(cardB.priceHistory).length).toBeGreaterThan(0);
  });

  it("parseGradedSales on the live-captured sample: all graders, ace10 included", () => {
    expect(parseGradedSales(cardA.ebay)).toEqual([
      { grade: "psa9", salesCount: 1, confidence: "low" },
      { grade: "psa10", salesCount: 14, confidence: "high" },
      { grade: "ace10", salesCount: 1, confidence: "low" },
    ]);
  });
});

describe("parseGradedPrices", () => {
  const price = (usd: number, count = 3) => ({ count, medianPrice: usd - 1, smartMarketPrice: { price: usd } });

  it("keeps every grader and half grade verbatim, and leaves whole PSA grades to price_latest", () => {
    const rows = parseGradedPrices({
      salesByGrade: { psa10: price(400), psa8_5: price(90), tag10: price(300), cgc9_5: price(120), ace9: price(40) },
      priceHistory: { tag10: { "2026-12-16": { average: 310 }, "2025-05-03": { average: 200 } }, ace9: {} },
    });
    expect(rows).toEqual([
      { grade: "psa8_5", label: "", usd: 90, salesCount: 3, lastSale: null },
      { grade: "tag10", label: "", usd: 300, salesCount: 3, lastSale: "2026-12-16" },
      { grade: "cgc9_5", label: "", usd: 120, salesCount: 3, lastSale: null },
      { grade: "ace9", label: "", usd: 40, salesCount: 3, lastSale: null },
    ]);
  });

  it("prices each tier of a 10 on its own sales; unlabeled listings name no tier", () => {
    const rows = parseGradedPrices({ salesByGrade: {
      cgc10: { ...price(100, 9), labels: { pristine: price(250, 2), gemMint: price(80, 5), unlabeled: price(90, 2), perfect: { count: 0 } } },
      // PPT keeps Black Label out of bgs10's own stats, which can leave the grade itself empty.
      bgs10: { count: 0, medianPrice: null, labels: { blackLabel: price(5000, 1) } },
    } });
    expect(rows.map((r) => [r.grade, r.label, r.usd, r.salesCount])).toEqual([
      ["cgc10", "", 100, 9], ["cgc10", "pristine", 250, 2], ["cgc10", "gemMint", 80, 5], ["bgs10", "blackLabel", 5000, 1],
    ]);
  });

  it("never writes a price without a sale, a non-positive price, or a grade no company issues", () => {
    expect(parseGradedPrices({ salesByGrade: {
      tag9: { count: 0, medianPrice: 50 }, tag8: { medianPrice: 50 }, tag7: { count: 2, medianPrice: 0 },
      psa9_69: price(5), bgs9_2: price(5), cgc10_5: price(5), cgc11: price(5), auth: price(5), tag6: null,
    } })).toEqual([]);
    for (const junk of [null, undefined, "x", {}, { salesByGrade: "nope" }]) expect(parseGradedPrices(junk)).toEqual([]);
  });

  it("takes the median where PPT flags its smart price as an outlier", () => {
    const [flagged, plain] = parseGradedPrices({
      salesByGrade: { tag10: price(9000), tag9: price(60) }, smartPriceOutlierByGrade: { tag10: true, tag9: false },
    });
    expect([flagged.usd, plain.usd]).toEqual([8999, 60]);
  });

  it("reads the real captured sample", () => {
    const fixture = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures", "ppt-enrichment-sample.json"), "utf8"));
    expect(parseGradedPrices(fixture.data[0].ebay)).toEqual([
      { grade: "ace10", label: "", usd: 26.87, salesCount: 1, lastSale: "2026-05-21" },
    ]);
  });
});
