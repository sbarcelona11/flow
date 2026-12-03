import { type Point, resolvePositions } from './layout';

/** One step of a loop's body as `loop_body` answers it: names and edges only, never instructions or settings. */
export interface LoopBodyStep {
  key: string;
  name: string;
  kind: string;
  /** Null when the body's author never placed the step. */
  position: Point | null;
  dependsOn: string[];
}

export interface LoopBody {
  bodyId: number | null;
  name: string | null;
  available: boolean;
  editPath: string | null;
  steps: LoopBodyStep[];
}

const FRAME_PREFIX = 'loop:';

/** The id of the frame node drawn for a For each node's body. */
export const loopFrameId = (stepId: number) => `${FRAME_PREFIX}${stepId}`;
export const isLoopFrameId = (nodeId: string) => nodeId.startsWith(FRAME_PREFIX);

const SCALE = 0.55;
const BOX = { width: 150, height: 40 };
const PADDING = 12;
const EMPTY_SIZE = { width: 220, height: 64 };

export interface PlacedStep extends Point {
  key: string;
}

export interface BodyLayout {
  boxes: PlacedStep[];
  edges: { from: string; to: string; x1: number; y1: number; x2: number; y2: number }[];
  box: { width: number; height: number };
  size: { width: number; height: number };
}

/**
 * The body's steps as small boxes: stored positions keep their shape (scaled down and moved to the corner), the steps
 * with none are laid out like the canvas does for a draft.
 */
export function layoutBody(steps: LoopBodyStep[]): BodyLayout {
  if (steps.length === 0) return { boxes: [], edges: [], box: BOX, size: EMPTY_SIZE };
  const numbered = new Map(steps.map((step, index) => [step.key, index + 1]));
  const spots = resolvePositions(
    steps.map((step, index) => ({
      id: index + 1,
      position: index,
      dependsOnStepIds: step.dependsOn.map((key) => numbered.get(key)).filter((id): id is number => id !== undefined),
      canvasPosition: step.position,
    })),
  );
  const scaled = steps.map((step, index) => {
    const at = spots.get(index + 1) as Point;
    return { key: step.key, x: at.x * SCALE, y: at.y * SCALE };
  });
  const left = Math.min(...scaled.map((p) => p.x));
  const top = Math.min(...scaled.map((p) => p.y));
  const boxes = scaled.map((p) => ({
    key: p.key,
    x: Math.round(p.x - left) + PADDING,
    y: Math.round(p.y - top) + PADDING,
  }));
  const at = new Map(boxes.map((b) => [b.key, b]));
  const edges = steps.flatMap((step) =>
    step.dependsOn
      .filter((from) => at.has(from) && from !== step.key)
      .map((from) => {
        const a = at.get(from) as PlacedStep;
        const b = at.get(step.key) as PlacedStep;
        return {
          from,
          to: step.key,
          x1: a.x + BOX.width,
          y1: a.y + BOX.height / 2,
          x2: b.x,
          y2: b.y + BOX.height / 2,
        };
      }),
  );
  return {
    boxes,
    edges,
    box: BOX,
    size: {
      width: Math.max(...boxes.map((b) => b.x)) + BOX.width + PADDING,
      height: Math.max(...boxes.map((b) => b.y)) + BOX.height + PADDING,
    },
  };
}
