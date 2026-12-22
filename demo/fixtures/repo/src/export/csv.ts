import type { Note } from "../types";

const cell = (v: string) => `"${v.replaceAll('"', '""')}"`;

// The notes as CSV, one row each.
export const toCsv = (notes: Note[]): string =>
  ["title,folder,updated", ...notes.map((n) => [n.title, n.folder, n.updatedAt].map(cell).join(","))].join("\r\n");

export const download = (notes: Note[]) => new Blob([toCsv(notes)], { type: "text/csv" });
