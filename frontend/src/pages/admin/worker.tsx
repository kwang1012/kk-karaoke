import { AdminListSkeleton, WorkerStatusSkeleton } from 'src/components/AdminSkeleton';
import { usePageTitle } from 'src/hooks/documentTitle';
import { CircleAlert } from 'lucide-react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { useEffect, useState } from 'react';
import { admin, errorText, type TaskInfo } from 'src/apis/admin';
import { Button } from 'src/components/ui/button';
import { Progress } from 'src/components/ui/progress';
import { en } from 'src/i18n/en';
import { orderedStages, type StageState } from 'src/utils/stages';
import { useT, type TranslationKey } from 'src/i18n';
import { cn } from 'src/lib/utils';

/** Quick while the worker has something to do, slow when it is idle; failures are rare, and refetch on focus anyway. */
const BUSY_POLL_MS = 3000;
const IDLE_POLL_MS = 10_000;
const FAILURES_POLL_MS = 30_000;

const STAGE_DOT: Record<StageState, string> = {
  pending: 'bg-muted-foreground/30',
  running: 'bg-primary animate-pulse',
  done: 'bg-success',
  error: 'bg-destructive',
};

/** 45s, 3:07, 1:02:09: how long something has taken. */
function duration(seconds: number): string {
  const s = Math.max(0, Math.round(seconds));
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  return m < 60 ? `${m}:${String(s % 60).padStart(2, '0')}` : `${Math.floor(m / 60)}:${String(m % 60).padStart(2, '0')}:${String(s % 60).padStart(2, '0')}`;
}

/** A song's stages as a row of dots with names and how long each took (so far, while running), and how far the
 *  vocal separation has got. `now` is the server's clock in seconds, ticking. */
function Stages({ task, now }: { task: TaskInfo; now: number }) {
  const t = useT();
  const stages = orderedStages(task.stages);
  if (stages.length === 0) return null;
  const vocalsRunning = task.stages?.vocals === 'running' && task.progress !== undefined;
  return (
    <div className="mt-1.5 flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground">
      {stages.map(({ name, state }) => (
        <span key={name} className={cn('flex items-center gap-1.5', state === 'running' && 'font-medium text-foreground')}>
          <span className={cn('size-1.5 rounded-full', STAGE_DOT[state])} />
          {t(`stage.${name}`)}
          {name === 'vocals' && vocalsRunning && ` ${Math.round(task.progress! * 100)}%`}
          {task.times?.[name] && (
            <span className="tabular-nums opacity-70">{duration(task.times[name]!.took ?? now - task.times[name]!.start)}</span>
          )}
        </span>
      ))}
    </div>
  );
}

/** Stop a task, or every copy of it: a waiting one never starts, a running one stops at its next checkpoint (seconds). */
function CancelButton({ ids }: { ids: string[] }) {
  const t = useT();
  const queryClient = useQueryClient();
  const [asking, setAsking] = useState(false);
  const cancel = useMutation({
    mutationFn: () => Promise.all(ids.map((id) => admin.cancelTask(id))),
    onSettled: () => { setAsking(false); queryClient.invalidateQueries({ queryKey: ['admin', 'worker'] }); },
  });
  if (ids.length === 0) return null;
  if (cancel.isSuccess) return <span className="text-xs text-muted-foreground">{t('admin.worker.cancelling')}</span>;
  if (!asking) return <Button variant="outline" size="sm" onClick={() => setAsking(true)}>{t('admin.worker.cancel')}</Button>;
  return (
    <span className="flex items-center gap-2">
      <span className="text-xs text-muted-foreground">{t('admin.worker.cancelConfirm')}</span>
      <Button size="sm" className="bg-destructive text-white hover:bg-destructive/90" disabled={cancel.isPending} onClick={() => cancel.mutate()}>{t('admin.worker.cancel')}</Button>
      <Button variant="ghost" size="sm" onClick={() => setAsking(false)}>{t('admin.worker.keep')}</Button>
      {cancel.isError && <span role="alert" className="text-xs text-destructive">{t('admin.worker.cancelFailed', { error: errorText(cancel.error) })}</span>}
    </span>
  );
}

/** A server that predates titles sends only Celery's repr of the arguments: pull the song's name and id out of it. */
function fromArgs(args: string | null): { title?: string; trackId?: string } {
  if (!args) return {};
  const title = /'name': (?:'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)")/.exec(args);
  const id = /^\[\{?'?(?:id': ')?([\w-]{6,})'/.exec(args);
  return { title: title?.[1] ?? title?.[2], trackId: id?.[1] };
}

type Row = { key: string; task: TaskInfo; ids: string[]; title: string; subtitle: string };

/** One row per piece of work: identical tasks (two retries for the same song) collapse into one, cancelled together. */
function toRows(tasks: TaskInfo[], t: ReturnType<typeof useT>): Row[] {
  const rows = new Map<string, Row>();
  tasks.forEach((task, i) => {
    const guess = fromArgs(task.args);
    const trackId = task.track_id ?? guess.trackId;
    const title = task.title ?? guess.title ?? (trackId ? t('admin.worker.unknownSong', { id: trackId }) : String(task.args ?? ''));
    const kind = task.name && `admin.worker.task.${task.name}` in en ? t(`admin.worker.task.${task.name}` as TranslationKey) : task.name;
    const key = `${task.name}|${trackId ?? task.args ?? i}`;
    const existing = rows.get(key);
    if (existing) {
      if (task.id) existing.ids.push(task.id);
      return;
    }
    const subtitle = [task.artists?.join(', '), task.name !== 'process_request' ? kind : null].filter(Boolean).join(' · ');
    rows.set(key, { key, task, ids: task.id ? [task.id] : [], title, subtitle });
  });
  return [...rows.values()];
}

/** What a task is, in words: the song and its artists, and what is being done to it. */
function TaskList({ tasks, empty, now }: { tasks: TaskInfo[]; empty: string; now: number }) {
  const t = useT();
  if (tasks.length === 0) return <p className="px-4 py-3 text-sm text-muted-foreground">{empty}</p>;
  return (
    <ul className="divide-y">
      {toRows(tasks, t).map(({ key, task, ids, title, subtitle }) => (
        <li key={key} className="flex items-start gap-3 px-4 py-2.5 text-sm">
          <div className="min-w-0 flex-1">
            <div className="flex items-baseline gap-2">
              <span className="truncate font-medium">{title}</span>
              {task.started !== undefined && (
                <span className="shrink-0 text-xs tabular-nums text-muted-foreground">{duration(now - task.started)}</span>
              )}
            </div>
            {subtitle && <div className="truncate text-xs text-muted-foreground">{subtitle}</div>}
            <Stages task={task} now={now} />
            {task.stages?.vocals === 'running' && task.progress !== undefined && (
              <Progress value={task.progress * 100} className="mt-1.5 h-1 max-w-xs" />
            )}
          </div>
          <CancelButton ids={ids} />
        </li>
      ))}
    </ul>
  );
}

function Card({ title, children, action }: { title: string; children: React.ReactNode; action?: React.ReactNode }) {
  return (
    <section className="shrink-0 overflow-hidden rounded-2xl border bg-card">
      <div className="flex items-center justify-between border-b px-4 py-2">
        <h2 className="text-xs font-medium tracking-wide text-muted-foreground uppercase">{title}</h2>
        {action}
      </div>
      {children}
    </section>
  );
}

/** Is the worker alive, what is it doing, what is waiting, and what has gone wrong lately. */
export default function AdminWorker() {
  const t = useT();
  usePageTitle(`${t('admin.worker')} - ${t('admin.title')}`);
  const statusQuery = useQuery({
    queryKey: ['admin', 'worker'], queryFn: ({ signal }) => admin.worker(signal),
    refetchInterval: (query) => {
      const s = query.state.data;
      return s && s.online && !s.active.length && !s.reserved.length && !s.waiting ? IDLE_POLL_MS : BUSY_POLL_MS;
    },
    retry: false,
  });
  const failuresQuery = useQuery({
    queryKey: ['admin', 'failures'], queryFn: ({ signal }) => admin.failures(signal),
    refetchInterval: FAILURES_POLL_MS, retry: false,
  });
  const status = statusQuery.data;
  // The server's clock, ticking every second between polls, so elapsed times run live and agree with the worker's.
  const [, setTick] = useState(0);
  useEffect(() => { const id = setInterval(() => setTick((n) => n + 1), 1000); return () => clearInterval(id); }, []);
  const now = status ? status.now + (Date.now() - statusQuery.dataUpdatedAt) / 1000 : 0;
  const failures = failuresQuery.data ?? [];
  const error = statusQuery.error ?? failuresQuery.error;

  return (
    <div className="mx-auto flex min-h-full w-full max-w-4xl flex-col gap-4 p-4">
      {error && <div role="alert" className="rounded-lg border border-destructive px-3 py-2 text-sm text-destructive">{errorText(error)}</div>}
      {statusQuery.isPending && <WorkerStatusSkeleton />}
      {status && (
        <>
          <div className="flex shrink-0 items-center gap-3 rounded-2xl border bg-card px-4 py-3">
            <span className={cn('size-3 rounded-full', status.online ? 'bg-success' : 'bg-destructive')} />
            <div>
              <div className="font-medium">{status.online ? t('admin.worker.online') : t('admin.worker.offline')}</div>
              <div className="text-sm text-muted-foreground">
                {status.online ? status.workers.join(', ') : status.error ?? t('admin.worker.offlineHint')}
              </div>
            </div>
          </div>
          <Card title={t('admin.worker.active')}><TaskList tasks={status.active} empty={t('admin.worker.idle')} now={now} /></Card>
          <Card title={`${t('admin.worker.waiting')} · ${status.waiting + status.reserved.length}`}>
            <TaskList tasks={[...status.reserved, ...status.queued]} empty={t('admin.worker.emptyQueue')} now={now} />
          </Card>
        </>
      )}
      <Card
        title={`${t('admin.worker.failures')} · ${failuresQuery.isPending ? '…' : failures.length}`}
        action={failures.length > 0 && (
          <Button variant="outline" size="sm" onClick={() => admin.clearFailures().then(() => failuresQuery.refetch())}>{t('common.clear')}</Button>
        )}
      >
        {failuresQuery.isPending ? (
          <AdminListSkeleton rows={3} lines={2} actions={0} framed={false} />
        ) : failuresQuery.isError && !failuresQuery.data ? null : failures.length === 0 ? (
          <p className="px-4 py-3 text-sm text-muted-foreground">{t('admin.worker.noFailures')}</p>
        ) : (
          <ul className="divide-y">
            {failures.map((f, i) => (
              <li key={i} className="flex gap-3 px-4 py-2 text-sm">
                <CircleAlert className="mt-0.5 size-4 shrink-0 text-destructive" />
                <div className="min-w-0">
                  <div>
                    <span className="font-medium">{f.name ?? f.trackId}</span>
                    <span className="text-muted-foreground"> · {f.kind} · {new Date(f.time).toLocaleString()}</span>
                  </div>
                  <div className="break-words font-mono text-xs text-muted-foreground">{f.error}</div>
                </div>
              </li>
            ))}
          </ul>
        )}
      </Card>
    </div>
  );
}
