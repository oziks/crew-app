import { index } from "./store";

export const search = (query: string) => {
  return index.search(query);
};
