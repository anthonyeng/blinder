"use client";

import { useCallback, useEffect, useState, type SetStateAction } from "react";
import { apiJson } from "@/lib/api";
import type { Page } from "@/lib/types";

export interface PagedList<T> {
  items: T[];
  setItems: (update: SetStateAction<T[]>) => void;
  /** True while the first page for the current query is loading, or while loading more. */
  loading: boolean;
  error: string | null;
  hasMore: boolean;
  loadMore: () => void;
  reload: () => void;
}

interface ListState<T> {
  /** The query these items belong to; differs from the current key while a new query loads. */
  key: string | null;
  items: T[];
  cursor: string | null;
  error: string | null;
}

function message(err: unknown): string {
  return err instanceof Error ? err.message : "Could not load.";
}

/**
 * A newest-first list read with the API's `before` cursor (GET path?limit=&before=).
 * Changing `params` (e.g. a search query) restarts the list from the top; the old
 * items stay on screen until the new ones arrive.
 */
export function usePagedList<T extends { id: string }>(
  path: string,
  params: Record<string, string | undefined> = {},
  limit = 50,
): PagedList<T> {
  const paramsKey = JSON.stringify(params);
  const [generation, setGeneration] = useState(0);
  const key = `${path}?${paramsKey}#${generation}`;
  const [state, setState] = useState<ListState<T>>({ key: null, items: [], cursor: null, error: null });
  const [loadingMore, setLoadingMore] = useState(false);

  const urlFor = useCallback(
    (before: string | null) => {
      const qs = new URLSearchParams({ limit: String(limit) });
      for (const [k, v] of Object.entries(JSON.parse(paramsKey) as Record<string, string | undefined>)) {
        if (v) qs.set(k, v);
      }
      if (before) qs.set("before", before);
      return `${path}?${qs.toString()}`;
    },
    [path, paramsKey, limit],
  );

  // First page for the current query. Results for a stale query are dropped.
  useEffect(() => {
    let alive = true;
    apiJson<Page<T>>(urlFor(null))
      .then((page) => {
        if (alive) setState({ key, items: page.items, cursor: page.next_before, error: null });
      })
      .catch((err: unknown) => {
        if (alive) setState((s) => ({ ...s, key, cursor: null, error: message(err) }));
      });
    return () => {
      alive = false;
    };
  }, [key, urlFor]);

  const firstLoading = state.key !== key;

  const loadMore = useCallback(() => {
    if (loadingMore || firstLoading || !state.cursor) return;
    const forKey = state.key;
    setLoadingMore(true);
    apiJson<Page<T>>(urlFor(state.cursor))
      .then((page) =>
        setState((s) => {
          if (s.key !== forKey) return s;
          const seen = new Set(s.items.map((i) => i.id));
          return {
            ...s,
            items: [...s.items, ...page.items.filter((i) => !seen.has(i.id))],
            cursor: page.next_before,
            error: null,
          };
        }),
      )
      .catch((err: unknown) => setState((s) => (s.key === forKey ? { ...s, error: message(err) } : s)))
      .finally(() => setLoadingMore(false));
  }, [loadingMore, firstLoading, state.cursor, state.key, urlFor]);

  const setItems = useCallback((update: SetStateAction<T[]>) => {
    setState((s) => ({ ...s, items: typeof update === "function" ? update(s.items) : update }));
  }, []);

  const reload = useCallback(() => setGeneration((g) => g + 1), []);

  return {
    items: state.items,
    setItems,
    loading: firstLoading || loadingMore,
    error: state.error,
    hasMore: !firstLoading && Boolean(state.cursor),
    loadMore,
    reload,
  };
}
