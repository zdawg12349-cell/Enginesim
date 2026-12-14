// Worker entry: renders sound groups off the main thread. Built as its own
// bundle and inlined into the page (see scripts/build.mjs).

import { groupJobs, type VoiceData } from "./synth";

interface Request {
  id: number;
  group: string;
  voice?: VoiceData;
}

const scope = self as unknown as {
  onmessage: ((e: MessageEvent<Request>) => void) | null;
  postMessage(message: unknown, transfer?: Transferable[]): void;
};

scope.onmessage = (e) => {
  const { id, group, voice } = e.data;
  try {
    for (const job of groupJobs(group, voice)) {
      const data = job.render();
      scope.postMessage({ id, info: job.info, data }, [data.buffer]);
    }
    scope.postMessage({ id, done: true });
  } catch (err) {
    scope.postMessage({ id, error: err instanceof Error ? err.message : String(err) });
  }
};
