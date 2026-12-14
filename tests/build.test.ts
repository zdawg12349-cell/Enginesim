// The release packaging: the zip writer used by scripts/build.mjs.
import { describe, expect, it } from "vitest";
import { inflateRawSync } from "node:zlib";
// @ts-expect-error plain JavaScript build helper without type declarations
import { crc32, makeZip } from "../scripts/zip.mjs";

interface Entry {
  name: string;
  data: Buffer;
}

/** Reads a zip through its central directory (as unzip tools do). */
function readZip(zip: Buffer): Entry[] {
  const end = zip.length - 22;
  expect(zip.readUInt32LE(end)).toBe(0x06054b50);
  const count = zip.readUInt16LE(end + 10);
  let p = zip.readUInt32LE(end + 16);
  const out: Entry[] = [];
  for (let i = 0; i < count; i++) {
    expect(zip.readUInt32LE(p)).toBe(0x02014b50);
    const method = zip.readUInt16LE(p + 10);
    const crc = zip.readUInt32LE(p + 16);
    const packedSize = zip.readUInt32LE(p + 20);
    const size = zip.readUInt32LE(p + 24);
    const nameLength = zip.readUInt16LE(p + 28);
    const local = zip.readUInt32LE(p + 42);
    const name = zip.subarray(p + 46, p + 46 + nameLength).toString("utf8");
    expect(zip.readUInt32LE(local)).toBe(0x04034b50);
    const start = local + 30 + zip.readUInt16LE(local + 26) + zip.readUInt16LE(local + 28);
    const packed = zip.subarray(start, start + packedSize);
    const data = method === 8 ? inflateRawSync(packed) : Buffer.from(packed);
    expect(data.length).toBe(size);
    expect(crc32(data)).toBe(crc);
    out.push({ name, data });
    p += 46 + nameLength;
  }
  return out;
}

describe("zip writer", () => {
  it("computes the standard CRC-32", () => {
    expect(crc32(Buffer.from("123456789"))).toBe(0xcbf43926);
    expect(crc32(Buffer.alloc(0))).toBe(0);
  });

  it("writes archives that read back exactly", () => {
    const page = Buffer.from("<!doctype html>" + "x".repeat(50_000));
    const zip: Buffer = makeZip([
      { name: "EngineWorkshop/", data: "" },
      { name: "EngineWorkshop/index.html", data: page },
      { name: "EngineWorkshop/README.txt", data: Buffer.from("Read me") },
    ]);
    const entries = readZip(zip);
    expect(entries.map((e) => e.name)).toEqual(["EngineWorkshop/", "EngineWorkshop/index.html", "EngineWorkshop/README.txt"]);
    expect(entries[1].data.equals(page)).toBe(true);
    expect(entries[2].data.toString()).toBe("Read me");
    // Compressed.
    expect(zip.length).toBeLessThan(page.length / 10);
  });

  it("is deterministic", () => {
    const make = (): Buffer => makeZip([{ name: "a.txt", data: Buffer.from("same input") }]);
    expect(make().equals(make())).toBe(true);
  });
});
