export type ParsedCsv = { headers: string[]; rows: string[][] };

/** Parse RFC 4180 style CSV without trimming headers or cell values. */
export function parseCsv(text: string): ParsedCsv {
  const source = text.replace(/^\uFEFF/, "");
  if (!source.trim()) throw new Error("CSV contains no data.");

  const records: string[][] = [];
  let record: string[] = [];
  let cell = "";
  let quoted = false;
  let afterQuote = false;

  const finishRecord = () => {
    record.push(cell);
    if (record.some(value => value.trim() !== "")) records.push(record);
    record = [];
    cell = "";
    afterQuote = false;
  };

  for (let index = 0; index < source.length; index += 1) {
    const character = source[index];
    if (quoted) {
      if (character === '"' && source[index + 1] === '"') {
        cell += '"';
        index += 1;
      } else if (character === '"') {
        quoted = false;
        afterQuote = true;
      } else {
        cell += character;
      }
      continue;
    }

    if (character === ",") {
      record.push(cell);
      cell = "";
      afterQuote = false;
    } else if (character === "\r" || character === "\n") {
      if (character === "\r" && source[index + 1] === "\n") index += 1;
      finishRecord();
    } else if (character === '"') {
      if (cell !== "" || afterQuote) throw new Error("CSV is invalid: unexpected quote in an unquoted field.");
      quoted = true;
    } else {
      if (afterQuote) throw new Error("CSV is invalid: unexpected text after a quoted field.");
      cell += character;
    }
  }

  if (quoted) throw new Error("CSV is invalid: a quoted field was not closed.");
  if (record.length > 0 || cell !== "" || afterQuote) finishRecord();
  if (!records.length || !records[0].some(header => header.trim() !== "")) {
    throw new Error("CSV needs a header row.");
  }

  const headers = [...records[0]];
  const rows = records.slice(1);
  if (!rows.length) throw new Error("CSV has headers but no data rows.");

  // Keep every cell when a valid row has more fields than its header record.
  const width = Math.max(headers.length, ...rows.map(row => row.length));
  while (headers.length < width) headers.push(`Column ${headers.length + 1}`);
  return {
    headers,
    rows: rows.map(row => Array.from({ length: width }, (_, index) => row[index] ?? "")),
  };
}

export function csvRpcPayload(text: string, parsed: ParsedCsv) {
  return { headers: parsed.headers, rows: parsed.rows, sourceText: text };
}

