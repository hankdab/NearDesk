export const start: (surface: string, width: number, height: number, rate: number) => boolean;
export const push: (bytes: ArrayBuffer, sequence: number, config: boolean, keyFrame: boolean) => number;
export const poll: () => number;
export const stop: () => void;
