import { Check, Flag, Loader2, Play } from 'lucide-react';
import type { LyricsReport } from 'src/apis/admin';
import { Button } from 'src/components/ui/button';
import { Tooltip } from 'src/components/ui/tooltip';
import { useT } from 'src/i18n';

/** 2:15 for 135 seconds. */
export const clock = (seconds: number) => `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, '0')}`;

/** This song's lyrics were reported: how often, where in the song, and a way to say it has been dealt with. */
export default function ReportBanner({ report, resolving, onSeek, onResolve }: {
  report: LyricsReport;
  resolving: boolean;
  /** Play from a place a singer pointed at. */
  onSeek: (seconds: number) => void;
  onResolve: () => void;
}) {
  const t = useT();
  return (
    <div role="status" className="flex flex-wrap items-center gap-x-3 gap-y-2 rounded-lg border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-sm text-amber-800 dark:text-amber-300">
      <Flag aria-hidden="true" className="size-4 shrink-0" />
      <span className="min-w-0">
        {t('editor.reported', { count: report.count })} · {new Date(report.lastReported * 1000).toLocaleString()}
      </span>
      {report.positions.length > 0 && (
        <span className="flex flex-wrap items-center gap-1.5">
          <span className="text-xs opacity-80">{t('editor.reported.at')}</span>
          {report.positions.map((p) => (
            <Tooltip key={p} title={t('editor.reported.play', { time: clock(p) })} side="bottom">
              <button
                onClick={() => onSeek(p)}
                className="inline-flex items-center gap-1 rounded-full border border-amber-500/40 bg-background/60 px-2 py-0.5 text-xs font-medium tabular-nums hover:bg-amber-500/20"
              >
                <Play className="size-3" />
                {clock(p)}
              </button>
            </Tooltip>
          ))}
        </span>
      )}
      <Button size="sm" variant="outline" className="ml-auto" disabled={resolving} onClick={onResolve}>
        {resolving ? <Loader2 className="animate-spin" /> : <Check />}
        {t('editor.reported.resolve')}
      </Button>
    </div>
  );
}
