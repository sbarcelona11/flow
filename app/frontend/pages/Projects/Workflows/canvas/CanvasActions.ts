import { createContext, useContext } from 'react';

import type { ReviewerOptions } from '../ApprovalReviewersField';
import type { IssueFix } from '../dataFlow';

import type { BindingOption } from './connections';
import type { StartOutput } from './useStartOutputs';

export interface CanvasActions {
  editable: boolean;
  /** Names the approval nodes' reviewers; unknown ids read as "someone". */
  reviewerOptions?: ReviewerOptions;
  /** Steps `stepId` could be made to run after, read when a menu opens. */
  eligible: (stepId: number) => { id: number; name: string }[];
  runAfter: (stepId: number, dependencyId: number) => void;
  removeEdge: (edgeId: string) => void;
  /** Puts a new approval in front of an action, for the actions that send or cannot be undone. */
  addApprovalBefore: (actionId: number) => void;
  /** Out ports `stepId` could be fed from, read when a "Bind to…" menu opens. */
  bindingOptions: (stepId: number) => BindingOption[];
  bind: (stepId: number, argument: string, option: BindingOption) => void;
  unbind: (stepId: number, argument: string) => void;
  /** The label of an issue's fix button, or null to offer none (read-only, or nothing it could act on). */
  fixLabel: (fix: IssueFix) => string | null;
  applyFix: (stepId: number, fix: IssueFix) => void;
  /** Shows or hides the steps of a composite block's instance. This is view state, never saved. */
  toggleGroup: (instance: string) => void;
  /** Shows or hides the body of a For each node. View state, never saved. */
  toggleLoop: (stepId: number) => void;
  /** Reads a loop body again after it failed to load. */
  retryLoopBody: () => void;
  /** Clears the provenance of the instance's steps; they stay as ordinary steps. */
  ungroup: (instance: string) => void;
  /** Whether the manifest names an argument that binding this in port can write to. */
  groupPortBindable: (instance: string, port: string) => boolean;
  /** Out ports an in port of the group could be fed from, read when its "Bind to…" menu opens. */
  groupBindingOptions: (instance: string, port: string) => BindingOption[];
  bindGroupPort: (instance: string, port: string, option: BindingOption) => void;
  unbindGroupPort: (instance: string, port: string) => void;
  /** The workflow's port wiring is on and the canvas is editable: ports of stored instances accept connections. */
  wiring: boolean;
  /** Out ports an in port of an instance that stores its bindings could be fed from, read when its menu opens. */
  storedBindingOptions: (instance: string, port: string) => BindingOption[];
  /** Binds the port as a drag onto it would: the server checks the types first. */
  bindStoredPort: (instance: string, port: string, option: BindingOption) => void;
  /** The outputs of the Start node, offered by every in port's "Bind to…" menu. */
  startBindingOptions: () => StartOutput[];
  bindStartOutput: (instance: string, port: string, output: StartOutput) => void;
  /** Reads the Start outputs again after they failed to load. */
  retryStart: () => void;
  setStoredLiteral: (instance: string, port: string, text: string) => void;
  /** Stores the value typed into a port's field; `undefined` removes it. A port bound meanwhile is kept. */
  typeStoredLiteral: (instance: string, port: string, text: string | undefined) => void;
  /** Types a value into an unbound argument of a block step; `undefined` removes it. A bound argument is kept. */
  setArgumentLiteral: (stepId: number, argument: string, value: unknown) => void;
  /** Removes the binding from every step of the instance, and the dependency it created. */
  unbindStoredPort: (instance: string, port: string) => void;
  /**
   * Opens the node search with only the nodes that fit this port, beside the node, as a wire dropped on the canvas
   * would. Closing it without a pick puts focus on `returnTo`: the menu item that opened it is gone by then.
   */
  newNodeFromPort: (nodeId: string, handleId: string, returnTo: HTMLElement | null) => void;
  /** Sets one field of a step in the draft, through the same update as the side panel. */
  updateStepField: (stepId: number, field: string, value: unknown) => void;
  /** Selects the step, which opens it in the side panel. */
  openStep: (stepId: number) => void;
  /** Opens the asset viewer on the outputs of the step's latest attempt in the shown run. */
  openOutputs: (stepId: number) => void;
}

const none: CanvasActions = {
  editable: false,
  eligible: () => [],
  runAfter: () => {},
  removeEdge: () => {},
  addApprovalBefore: () => {},
  bindingOptions: () => [],
  bind: () => {},
  unbind: () => {},
  fixLabel: () => null,
  applyFix: () => {},
  toggleGroup: () => {},
  toggleLoop: () => {},
  retryLoopBody: () => {},
  ungroup: () => {},
  groupPortBindable: () => false,
  groupBindingOptions: () => [],
  bindGroupPort: () => {},
  unbindGroupPort: () => {},
  wiring: false,
  storedBindingOptions: () => [],
  bindStoredPort: () => {},
  startBindingOptions: () => [],
  bindStartOutput: () => {},
  retryStart: () => {},
  setStoredLiteral: () => {},
  typeStoredLiteral: () => {},
  setArgumentLiteral: () => {},
  unbindStoredPort: () => {},
  newNodeFromPort: () => {},
  updateStepField: () => {},
  openStep: () => {},
  openOutputs: () => {},
};

export const CanvasActionsContext = createContext<CanvasActions>(none);

export const useCanvasActions = () => useContext(CanvasActionsContext);

/**
 * Whether New node from this port… can open for a port: it has a type the search can match. Apart from the actions
 * because it is read while rendering, so it follows the draft, and only its readers re-render when the draft changes.
 */
export const PortStartContext = createContext<(nodeId: string, handleId: string) => boolean>(() => false);

export const useCanStartFromPort = () => useContext(PortStartContext);
