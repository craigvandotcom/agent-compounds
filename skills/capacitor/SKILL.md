---
name: capacitor
description: 'Use when planning or implementing Capacitor native app features on Next.js static export + React + SWR + Supabase (navigation, lifecycle, auth, storage, plugins, native feel, cold start, WKWebView, safe area). Triggers: "capacitor", "native app", "iOS", "Android", "WKWebView", "keep-mounted", "SWR cache", "static export", "Preferences storage", "plugin bridge". NOT for tests (testing), SQL/RLS (supabase), CSS bugs (ui-debug), or a11y (ac-polish).'
---

# Capacitor Native — Engineering Reference

> **Generic skill — method only, zero app facts.** App specifics (bundle IDs, schema names, domain rules, feature flows, env values) → read this app's `.claude/skills/CORE/SKILL.md`. Do not add app-specific facts here.

**The founding constraint:** This is a web app running inside a native shell. Users judge by *native app* standards — instant tab switches, no skeleton flashes, no animation replays, no random logouts, no battery drain. Every decision in this skill exists because of that constraint.

---

## When to Use

Load at the START of any session touching:

- Navigation, tab switching, routing, or view transitions
- Data fetching hooks, SWR configuration, or cache strategy
- Auth flows, session handling, or cold start
- Storage decisions (localStorage vs Preferences vs IndexedDB vs SQLite)
- iOS/Android app lifecycle, backgrounding, or App.resume
- Native plugin integration, feature gating, or custom Swift/Kotlin bridges
- Build, deployment, or App Store work
- **Planning any feature** — load before planning (`ac-plan`) or plan refinement (`ac-polish`)

**Scope — `(protected)/app/*` routes only.** This skill does not apply to web landing/marketing pages. `app/(public)/*` routes (e.g. `about`, `blog`, `privacy`, `terms`) are served by the full Next.js Vercel deployment — not WKWebView. For those routes: hover states are valid, `next/image` optimization is active, Server Components and middleware work, Core Web Vitals are the performance target, and `revalidateOnFocus: false` / `App.resume` patterns are irrelevant. `app/(auth)/*` is a mixed context — auth flows must work on both web and native (OAuth deep links).

**Not for:** Backend/API code with no native context; `(public)/*` landing/marketing pages; styling without native implications.

---

## Priority Guide

| Category | Impact | See |
|---|---|---|
| Plugin Availability Gating | CRITICAL | §1 |
| Keep-Mounted Tab Architecture | CRITICAL | §2 + `reference/navigation-architecture.md` |
| iOS WKWebView Lifecycle | CRITICAL | §3 |
| iOS Plugin Threading (MainActor) | CRITICAL | §4 |
| Cold-Start Auth Bootstrap | CRITICAL | `reference/cold-start-auth.md` |
| Supabase + Capacitor Lifecycle | CRITICAL | §8 + `reference/supabase-lifecycle.md` |
| Next.js Static Export Constraints | CRITICAL | §6 |
| Mobile Touch Rules | CRITICAL | §5 |
| isMountedRef in React Strict Mode | CRITICAL | §13 |
| SWR Discipline for Native Feel | HIGH | §7 + `reference/swr-native-discipline.md` |
| Storage Hierarchy | HIGH | §9 |
| Optimistic Writes + Thin Repo | HIGH | `reference/optimistic-writes.md` |
| Safe Area Handling | HIGH | §10 |
| Type-Safe Native Bridges | HIGH | `reference/advanced-native-patterns.md` |
| Parallel Data Fetching | CRITICAL | §15 + `reference/react-performance.md` |
| Bundle Size | CRITICAL | §15 + `reference/react-performance.md` |
| Re-render Optimization | MEDIUM-HIGH | `reference/react-performance.md` |
| Security | MEDIUM | `reference/security-capsec.md` |
| Distribution Stage Discipline | MEDIUM | §11 + `reference/distribution-stage.md` |
| Performance Targets | MEDIUM | §12 |
| Build & Deployment | MEDIUM | `reference/build-deploy.md` |
| Deep Linking | LOW-MEDIUM | `reference/deep-linking.md` |
| Plugin Ecosystem | LOW | `reference/plugin-catalog.md` |
| OTA Live Updates | LOW | §16 |

---

## Reference Files — Load On-Demand

| File | When to Read |
|---|---|
| `reference/navigation-architecture.md` | Full keep-mounted pattern, visitedTabs Set, visibility:hidden vs display:none, React 19 Activity upgrade path |
| `reference/swr-native-discipline.md` | Complete SWR cache strategy — dedup, pre-warming, key alignment, App.resume integration |
| `reference/cold-start-auth.md` | 6-case bootstrap contract, splash → JS handoff, 401 interceptor, 3-file module split |
| `reference/supabase-lifecycle.md` | Realtime setAuth, WKWebView suspension, JWT sign-out wipe ordering, cross-tab SIGNED_OUT |
| `reference/optimistic-writes.md` | SWR optimistic writes + rollback, thin repo indirection pattern |
| `reference/nextjs-static-export.md` | Static export config, what breaks, useParams workaround, dynamic imports |
| `reference/build-deploy.md` | Build commands, App Store checklist, Privacy Manifest, fastlane |
| `reference/advanced-native-patterns.md` | 4-layer custom plugin bridge, typed safeNativeCall wrapper |
| `reference/testing-debugging.md` | Capacitor plugin mocks, keep-mounted test patterns, crash diagnosis, WebView debugging |
| `reference/security-capsec.md` | Capsec scanner, WKWebView origin validation, production checklist |
| `reference/distribution-stage.md` | Stage table, IDB-delete trap, what NOT to build at Stage 0–1 |
| `reference/pwa-migration.md` | localStorage → Preferences adapter, CORS config, storage eviction, PKCE fix |
| `reference/plugin-catalog.md` | Full plugin list, install commands |
| `reference/react-performance.md` | Parallel fetching, bundle size, re-render optimisation, JS perf — all adapted for static export + Capacitor (no RSC/server patterns) |
| `reference/deep-linking.md` | Deep link listeners, test commands, associated domains |

---

## §1. Plugin Availability Gating (CRITICAL)

Every native plugin call must be gated. Never assume a plugin is available:

```typescript
import { Capacitor } from '@capacitor/core';

async function takePhoto() {
  if (!Capacitor.isPluginAvailable('Camera')) {
    return null; // web fallback — use <input type="file"> instead
  }
  return Camera.getPhoto({ quality: 80, resultType: CameraResultType.Uri });
}
```

**Camera:** Always `CameraResultType.Uri` on native — never Base64. WKWebView heap ceiling ~200MB; Base64 of full-resolution images causes OOM crashes. Fetch the blob at upload time only.

**Image picker on native:** `<input type="file">` returns an empty file list inside WKWebView PHPicker. Branch on `isNativePlatform()` and use `Camera.pickImages()` for multi-select flows.

**`safeNativeCall<T>(plugin, fn, fallback?)`** — typed wrapper with consistent availability gating, fallback, and structured error context. Use for all native calls in production code. Full pattern → `reference/advanced-native-patterns.md`.

---

## Deep Reference (`reference/patterns-deep-dive.md`)

- Detailed patterns for §2 Keep-Mounted Tabs, §3 App Lifecycle, §4 MainActor Threading, §5 Mobile Touch, §6 Static Export, §7 SWR, §8 Supabase, §9 Storage, §10 Safe Area, §11 Distribution, §12 Performance Targets, §13 Strict Mode, §14 Types, §15 React Perf, and §16 OTA live in `reference/patterns-deep-dive.md`.

## Supporting Skills

- `supabase` — SDK patterns, migrations, RLS, type generation
- `testing` — Vitest, RTL, Playwright; native plugin mock patterns in `reference/testing-debugging.md`
- `ac-qa` — device/simulator QA automation
- `ui-debug` — CSS/visual defect diagnosis
- `ui-brainstorm` — design alternatives and native UI ideation
