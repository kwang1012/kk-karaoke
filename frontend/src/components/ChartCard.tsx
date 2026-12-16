import { useQuery } from '@tanstack/react-query';
import placeholder from 'src/assets/placeholder.png';
import { Skeleton } from 'src/components/ui/skeleton';
import { cn } from 'src/lib/utils';
import { useT } from 'src/i18n';
import { api } from 'src/utils/api';
import { chartLabels } from 'src/utils/charts';
import type { Collection, Track } from 'src/models/spotify';

/** A chart's songs, under the key the playlist page uses, so opening the chart afterwards is instant. */
export function useChartTracks(chartId: string) {
  return useQuery({
    queryKey: ['playlist', chartId],
    queryFn: () =>
      api.get(`/playlist/${chartId}/tracks`).then(({ data }) => data as { collection: Collection; tracks: Track[] }),
    staleTime: 60 * 60 * 1000,
    retry: false,
  });
}

/** Four different covers of a chart's first songs, as one square. */
export function Mosaic({ covers, className }: { covers: string[]; className?: string }) {
  const cells = covers.length >= 4 ? covers.slice(0, 4) : covers.slice(0, 1);
  return (
    <div className={cn('grid aspect-square w-full overflow-hidden rounded-lg bg-muted shadow-md', cells.length === 4 && 'grid-cols-2 grid-rows-2', className)}>
      {(cells.length ? cells : [placeholder]).map((url, i) => (
        <img key={i} referrerPolicy="no-referrer" src={url} alt="" className="size-full object-cover" />
      ))}
    </div>
  );
}

/** A chart shown like a playlist: a four-song cover, its name and where it comes from. */
export function ChartCard({ source, sourceName, chart, onOpen }: {
  source: string;
  sourceName: string;
  chart: Collection;
  onOpen: (chart: Collection) => void;
}) {
  const t = useT();
  const { data, isLoading } = useChartTracks(chart.id);
  const { title, subtitle } = chartLabels(source, chart.id);
  const seen = new Set<string>();
  const covers: string[] = [];
  for (const track of data?.tracks ?? []) {
    const url = track.album?.images?.[0]?.url;
    if (url && !seen.has(url)) {
      seen.add(url);
      covers.push(url);
    }
  }
  return (
    <button className="w-full text-left" onClick={() => onOpen(data?.collection ?? chart)}>
      {isLoading ? <Skeleton className="aspect-square w-full rounded-lg" /> : <Mosaic covers={covers} />}
      <span className="mt-2 line-clamp-2 text-sm font-medium">{title ? t(title) : chart.name}</span>
      <span className="line-clamp-1 text-xs text-muted-foreground">
        {sourceName} · {t(subtitle)}
      </span>
    </button>
  );
}
