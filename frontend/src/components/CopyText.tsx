import { Check, Copy } from 'lucide-react';
import { useEffect, useRef, useState, type ReactNode } from 'react';
import { cn } from 'src/lib/utils';
import { copyToClipboard } from 'src/utils';

/** Text that copies `value` when clicked: a copy icon appears on hover, a check right after. */
export default function CopyText({ value, children, className }: { value: string; children: ReactNode; className?: string }) {
  const [copied, setCopied] = useState(false);
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  useEffect(() => () => clearTimeout(timer.current), []);

  return (
    <button
      type="button"
      className={cn('group/copy flex max-w-full cursor-pointer items-center gap-1.5 text-left', className)}
      onClick={() => {
        copyToClipboard(value).then(() => {
          setCopied(true);
          clearTimeout(timer.current);
          timer.current = setTimeout(() => setCopied(false), 1500);
        }, () => {});
      }}
    >
      <span className="truncate">{children}</span>
      {copied
        ? <Check className="size-[0.9em] shrink-0 text-green-500" />
        : <Copy className="size-[0.9em] shrink-0 text-muted-foreground opacity-0 transition-opacity group-hover/copy:opacity-100 group-focus-visible/copy:opacity-100" />}
    </button>
  );
}
