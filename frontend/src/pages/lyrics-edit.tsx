import { AdminListSkeleton, EditorRowsSkeleton, LoadingSkeleton } from 'src/components/AdminSkeleton';
import { Skeleton } from 'src/components/ui/skeleton';
import { usePageTitle } from 'src/hooks/documentTitle';
import { Loader2, Search, X } from 'lucide-react';
import { Virtuoso, type VirtuosoHandle } from 'react-virtuoso';
import { Button } from 'src/components/ui/button';
import { admin, adminSongsQuery, type AdminSong as Song } from 'src/apis/admin';
import type { Track } from 'src/models/spotify';
import { IconButton } from 'src/components/ui/button';
import { Input } from 'src/components/ui/input';
import { Separator } from 'src/components/ui/separator';
import { cn } from 'src/lib/utils';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useNavigate, useParams } from 'react-router-dom';
import LyricsEditor from 'src/components/LyricsEditor';
import ConfirmDialog from 'src/components/LyricsEditor/ConfirmDialog';
import { signedSeconds, toneClass, toneOf, type LyricsStatus } from 'src/components/LyricsEditor/info';
import LyricsEditorPlayer, { type PlayerHandle } from 'src/components/LyricsEditor/Player';
import { useT } from 'src/i18n';
import { useInfiniteQuery, useQuery, useQueryClient } from '@tanstack/react-query';

type Filter = 'all' | 'attention' | 'delayed';
const FILTER_TO_SONGS = { all: 'ready', attention: 'attention', delayed: 'delayed' } as const;
const FILTERS: Filter[] = ['all', 'attention', 'delayed'];

const toTrack = (song: Song): Track => ({
  id: song.id,
  name: song.name ?? '',
  artists: song.artists.map((name) => ({ id: '', name, uri: '' })),
  timeAdded: song.updated,
});
const toStatus = (song: Song): LyricsStatus => ({
  hasLyrics: song.lyrics.synced,
  hasPlain: song.lyrics.plain,
  confidence: song.lyrics.confidence as LyricsStatus['confidence'],
  source: song.lyrics.source,
  edited: song.lyrics.edited,
});

/** Where this page lives in the admin area; the song is the last part of the path. */
const BASE = '/admin/lyrics';

export default function LyricsEditView() {
  const t = useT();
  const { trackId } = useParams();
  const navigate = useNavigate();
  const listRef = useRef<VirtuosoHandle | null>(null);
  const playerRef = useRef<PlayerHandle | null>(null);
  const known = useRef<Record<string, Song>>({});
  const [query, setQuery] = useState('');
  const [search, setSearch] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const client = useQueryClient();
  const [dirty, setDirty] = useState(false);
  // Where the person wanted to go while edits were unsaved, until they say whether to leave.
  const [pendingTrack, setPendingTrack] = useState<string | null>(null);

  // The server searches and filters; typing waits a moment so each keystroke is not a request.
  useEffect(() => {
    const timer = setTimeout(() => setSearch(query.trim()), 250);
    return () => clearTimeout(timer);
  }, [query]);

  const songQuery = useInfiniteQuery(adminSongsQuery(search, FILTER_TO_SONGS[filter]));
  const pages = songQuery.data?.pages;
  const listed = useMemo(() => {
    // A song edited while scrolling can move between pages. Keep each ID once.
    const unique = new Map<string, Song>();
    for (const page of pages ?? []) for (const song of page.songs) if (!unique.has(song.id)) unique.set(song.id, song);
    return Array.from(unique.values());
  }, [pages]);
  for (const song of listed) known.current[song.id] = song;
  const loaded = !songQuery.isPending;
  const total = pages?.[0]?.total ?? 0;
  const counts = pages?.[0]?.counts;

  const loadStatuses = useCallback(() => {
    void client.invalidateQueries({ queryKey: ['admin-songs'] });
  }, [client]);

  // The open song may be outside the loaded pages (a link, or an edit that took it out of the filter).
  const current = known.current[trackId ?? ''];
  const lookup = useQuery({
    queryKey: ['lyrics-editor-song', trackId],
    queryFn: ({ signal }) => admin.songs({ q: trackId, filter: 'ready', limit: 10 }, signal)
      .then((page) => page.songs.find((song) => song.id === trackId) ?? null),
    enabled: !!trackId && !current,
    staleTime: 10 * 60 * 1000,
    retry: false,
  });
  const openSong = current ?? lookup.data ?? undefined;
  if (openSong) known.current[openSong.id] = openSong;

  // Search and filter narrow the list; they must not decide which song is open.
  const track: Track = openSong ? toTrack(openSong) : { id: '', name: t('editor.noTrack'), artists: [], timeAdded: Date.now() };
  const resolving = !!trackId && !openSong && (lookup.isPending || !loaded);

  usePageTitle(`${t('editor.pageTitle')} - ${t('admin.title')}`, track.id ? track : undefined);

  useEffect(() => {
    if (!trackId && listed.length > 0) {
      navigate(`${BASE}/${listed[0].id}`, { replace: true });
    }
  }, [trackId, listed[0]?.id]);

  // Bring the open song into view once, when it first shows up in the list.
  const scrolledTo = useRef<string | null>(null);
  useEffect(() => {
    if (!trackId || scrolledTo.current === trackId) return;
    const index = listed.findIndex((song) => song.id === trackId);
    if (index < 0) return;
    scrolledTo.current = trackId;
    listRef.current?.scrollIntoView({ index, behavior: 'auto' });
  }, [trackId, listed]);

  const [progress, setProgress] = useState(0);
  const [playing, setPlaying] = useState(false);

  const open = (id: string) => {
    if (id === trackId) return;
    if (dirty) setPendingTrack(id);
    else navigate(`${BASE}/${id}`);
  };

  return (
    <div className="grid h-full w-full grid-cols-[auto_minmax(0,1fr)] gap-3 bg-background p-3">
      <div className="grid h-full w-75 grid-rows-[auto_auto_1fr] gap-2 overflow-hidden rounded-2xl border bg-card">
        <div className="p-4">
          <h1 className="font-bold text-2xl">
            {t('nav.lyrics')}
          </h1>
          <div className="relative mt-4">
            <Search className="absolute top-1/2 left-2 size-5 -translate-y-1/2" />
            <Input
              className="h-10 px-9"
              placeholder={t('editor.searchTracks')}
              value={query}
              onChange={(e) => setQuery(e.target.value)}
            />
            <IconButton
              onClick={() => setQuery('')}
              className={cn('absolute top-1/2 right-0 -translate-y-1/2', !query && 'invisible')}
            >
              <X className="size-5" />
            </IconButton>
          </div>
          <div className="mt-3 flex flex-wrap items-center gap-2" role="group">
            {FILTERS.map((f) => (
              <button
                key={f}
                aria-pressed={filter === f}
                onClick={() => setFilter(f)}
                className={cn(
                  'rounded-full border px-3 py-1 text-xs font-medium transition-colors',
                  filter === f ? 'border-primary bg-primary/15 text-primary' : 'text-muted-foreground hover:bg-accent'
                )}
              >
                {f === 'all' ? t('editor.filter.all') : `${t(f === 'attention' ? 'editor.filter.attention' : 'editor.filter.delayed')} · ${counts?.[f] ?? '…'}`}
              </button>
            ))}
            <span className="ml-auto text-xs text-muted-foreground">{loaded ? t('editor.songs', { count: total }) : t('player.loading')}</span>
          </div>
        </div>
        <Separator />
        {!loaded ? <AdminListSkeleton rows={6} lines={2} actions={0} framed={false} /> : listed.length === 0 ? (
          <div className="grid place-items-center p-6 text-sm text-muted-foreground">{t('admin.songs.none')}</div>
        ) : (
          <Virtuoso
            ref={listRef}
            key={`${search}:${filter}`}
            style={{ height: '100%' }}
            data={listed}
            increaseViewportBy={300}
            endReached={() => {
              if (songQuery.hasNextPage && !songQuery.isFetching && !songQuery.isFetchNextPageError) {
                void songQuery.fetchNextPage({ cancelRefetch: false });
              }
            }}
            components={{ Footer: () => (
              <div className="flex h-10 items-center justify-center" role="status">
                {songQuery.isFetchingNextPage && <Loader2 className="size-4 animate-spin text-muted-foreground" />}
                {songQuery.isFetchNextPageError && (
                  <Button size="sm" variant="outline" onClick={() => void songQuery.fetchNextPage({ cancelRefetch: false })}>{t('common.retry')}</Button>
                )}
              </div>
            ) }}
            computeItemKey={(_, item) => item.id}
            itemContent={(_, item) => {
              const status = toStatus(item);
              return (
                <button
                  className={cn(
                    'flex w-full items-center gap-3 border-b border-border px-4 py-2 text-left transition-colors hover:bg-accent',
                    trackId === item.id && 'bg-primary/15 text-primary hover:bg-primary/20'
                  )}
                  onClick={() => open(item.id)}
                >
                  <span
                    className={cn('size-2.5 shrink-0 rounded-full', toneClass[toneOf(status)])}
                    title={status.confidence ? t(`editor.confidence.${status.confidence}` as any) : t('editor.confidence.none')}
                  />
                  <span className="min-w-0">
                    <span className="block truncate">{item.name ?? t('admin.unknown')}</span>
                    <span className="block truncate text-sm text-muted-foreground">{item.artists.join(', ')}</span>
                  </span>
                  {item.lyrics.delay !== 0 && (
                    <span title={t('editor.delay.badge', { delay: signedSeconds(item.lyrics.delay) })} className="ml-auto shrink-0 rounded-full border px-2 py-0.5 text-xs tabular-nums text-muted-foreground">
                      {signedSeconds(item.lyrics.delay)}
                    </span>
                  )}
                </button>
              );
            }}
          />
        )}
      </div>
      <div className="grid h-full w-full min-w-0 grid-cols-[minmax(0,1fr)] grid-rows-[1fr_auto] overflow-hidden rounded-2xl border bg-card px-10 py-5">
        {resolving || !loaded ? <EditorRowsSkeleton /> : <LyricsEditor
          track={track}
          progress={progress}
          playing={playing}
          playerRef={playerRef}
          onDirtyChange={setDirty}
          delay={openSong?.lyrics.delay ?? 0}
          onChanged={loadStatuses}
        />}
        {resolving || !loaded ? <LoadingSkeleton className="flex items-center gap-4 py-3">
          <Skeleton className="size-9 shrink-0 rounded-full" /><Skeleton className="h-2 flex-1 rounded-full" />
        </LoadingSkeleton> : <LyricsEditorPlayer ref={playerRef} track={track} onProgress={setProgress} onPlayingChange={setPlaying} />}
      </div>

      <ConfirmDialog
        open={pendingTrack !== null}
        title={t('editor.leaveTitle')}
        confirmLabel={t('editor.leave')}
        cancelLabel={t('editor.stay')}
        onConfirm={() => {
          const id = pendingTrack;
          setPendingTrack(null);
          setDirty(false);
          if (id) navigate(`${BASE}/${id}`);
        }}
        onCancel={() => setPendingTrack(null)}
      >
        <p>{t('editor.leaveBody')}</p>
      </ConfirmDialog>
    </div>
  );
}
