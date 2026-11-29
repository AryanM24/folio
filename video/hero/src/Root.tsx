import { Composition } from "remotion";
import { Hero, TOTAL } from "./Hero";

export const Root = () => (
  <Composition id="Hero" component={Hero} durationInFrames={TOTAL} fps={30} width={1600} height={1000} />
);
