# Empty account fallback and unified home AI rails

**Goal:** When account recommendations have no usable content, show original personal TMDB recommendations; render home AI with the exact existing home cards and left padding, without changing detail AI visuals.

**Topology:** Hybrid. Lead owns state/mode labels/status guards; one child owns presentation adapter and style tests. No new dependencies, live credential reads or paid AI requests.

**Settled:** Trend/AI/Douban order and ignored Douban network/realtime scope remain. Empty successful account result falls back; pending account/error retains explicit state until the result is known. Revalidation may restore account mode when content appears.

## Frozen UI contract for child

- AiRecommendationSection may add optional `layout: AiRecommendationLayout` with `detail` default and `home` opt-in. HomeAiRecommendationSection opts into home. Default details retain current 130x180 cards and keys.
- Home layout reuses HomeRailView/HomePosterCard, LayoutScale.cardWidth/gutter, SectionHeader and AppSpace.xl left=24; no copied card geometry. Add HomeRailKind.recommendAi only if required for honest semantic identity.
- Keep shared AI data/cache/refresh/feedback methods. Home card conversion uses callbacks to original AI cards, keeps watched/not-interested and title vs TMDB navigation.
- Keep stable outer AI sliver/key; style changes do not create extra paid requests.

## Tasks

1. Lead: RED account empty -> personal, restore account on changed result, pending/stale/login transitions; implement smallest complete state choice and dynamic label/status.
2. Child Boundary: lib/core/home_feed.dart, lib/ui/ai_content/ai_recommendation_section.dart, lib/ui/ai_content/home_ai_recommendation_section.dart, test/home_ai_recommendation_section_test.dart, test/ai_recommendation_section_test.dart, test/home_ai_rail_style_test.dart. At most 6 files.
3. Child captures Before with populated home AI and adjacent home reference at same viewport/theme, then RED/GREEN geometry/indent and shared semantics; no shared data services or HomePage edits.
4. Lead independently reads diff, runs risk-relevant state/UI/AI/detail regressions and clean analyze/diff; compares Before/After and records routed risks.

## Acceptance record

- Lead fallback core: 4 focused tests GREEN (`.local/home-empty-fallback-green.log`); pending/error do not claim empty; account revalidation restores account content.
- Style child `home-ai-style` run 1/3, 6 source/test files + 8 artifacts; geometry RED then 120 GREEN; alias callback collision reproduced and fixed with typed identity + title/year keys.
- Independent Lead run: 51 tests GREEN (`.local/home-consistency-independent.log`), full serial suite **638 tests passed** (`.local/home-consistency-final-acceptance.log`), all changed files analyze clean, `git diff --check` exit 0.
- Captures: `.local/home-ai-style/home-ai-style-{before,after}-{dark,light}.png`, 1100x900, same deterministic 4-item dataset plus adjacent home reference; measured card 195x332.5, poster 195x292.5 (2:3), gutter 12, X=24 at 1100x900 and 234x391/14.4 at 1600x1100.
- Detail AI default renderer unchanged: strict 130x180 and no-home-card guards.
