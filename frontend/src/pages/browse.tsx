import { usePageTitle } from 'src/hooks/documentTitle';
import { useState } from 'react';
import { api } from 'src/utils/api';
import { ChartCard } from 'src/components/ChartCard';
import { Outlet, useNavigate } from 'react-router-dom';
import { useQuery } from '@tanstack/react-query';
import AppScrollbar from 'src/components/Scrollbar';
import { Collection } from 'src/models/spotify';
import { cn } from 'src/lib/utils';
import { useT } from 'src/i18n';
import { PROVIDER_COLOR, PROVIDER_LOGO, type ChartSource } from 'src/utils/charts';
import { publicUrl } from 'src/utils/publicUrl';

export const fetchCharts = async (): Promise<ChartSource[]> =>
  api.get('/charts').then(({ data }) => data.sources || []);

export function ProviderMark({ source, className }: { source: string; className?: string }) {
  const logo = PROVIDER_LOGO[source];
  return logo ? (
    <img src={publicUrl(logo)} alt="" className={cn('size-6 shrink-0', className)} />
  ) : (
    <span
      className={cn('flex size-6 shrink-0 items-center justify-center rounded-md text-sm font-extrabold text-white', className)}
      style={{ background: PROVIDER_COLOR[source] }}
    >
      K
    </span>
  );
}

export function MainView() {
  const t = useT();
  usePageTitle(t('nav.browse'));
  const { data: chartSources } = useQuery({ queryKey: ['charts'], queryFn: fetchCharts, staleTime: 60 * 60 * 1000 });
  const [chartSource, setChartSource] = useState<string>(() => localStorage.getItem('chartSource') || 'kkbox');
  const activeSource = chartSources?.find((s) => s.id === chartSource) ?? chartSources?.[0];
  const navigate = useNavigate();

  const handleOnClickPlaylist = (playlist: Collection) => {
    navigate(`/playlist/${playlist.id}`, { state: { collection: playlist } });
  };

  return (
    <AppScrollbar className="h-full">
      <div className="w-full overflow-hidden px-4 pt-6 pb-8 md:px-8">
        <h1 className="text-2xl font-bold tracking-tight">{t('chart.title')}</h1>
        {chartSources && activeSource && (
          <>
            <div className="no-scrollbar mt-3 flex gap-2 overflow-x-auto">
              {chartSources.map((source) => (
                <button
                  key={source.id}
                  onClick={() => {
                    setChartSource(source.id);
                    localStorage.setItem('chartSource', source.id);
                  }}
                  className={cn(
                    'flex shrink-0 items-center gap-2 rounded-full border px-4 py-1.5 text-sm font-medium transition-colors',
                    activeSource.id === source.id ? 'border-transparent bg-foreground text-background' : 'text-muted-foreground hover:bg-accent hover:text-foreground'
                  )}
                >
                  <ProviderMark source={source.id} className="size-4 text-[10px]" />
                  {source.name}
                </button>
              ))}
            </div>
            <div className="mt-4 grid grid-cols-2 gap-4 sm:grid-cols-3 lg:grid-cols-4 xl:grid-cols-5">
              {activeSource.charts.map((chart) => (
                <ChartCard
                  key={chart.id}
                  source={activeSource.id}
                  sourceName={activeSource.name}
                  chart={chart as Collection}
                  onOpen={handleOnClickPlaylist}
                />
              ))}
            </div>
          </>
        )}
      </div>
    </AppScrollbar>
  );
}

function BrowseView() {
  return (
    <div className="overflow-hidden h-full">
      <Outlet />
    </div>
  );
}

export default BrowseView;
