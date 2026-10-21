# Facility slot display times

The availability API generates instants in UTC from the facility's opening hours.
Some mobile browsers have outdated timezone rules and can display these instants
one hour early. Opening hours are plain text, so the header can still look correct.

`get_pitch_availability_local` wraps the existing authenticated read function and
adds server-calculated local start/end timestamps. The slot cards, date groups,
and confirmation dialog format those wall times through UTC, preserving localized
digits without consulting the device's facility timezone rules. Midnight uses
the 00:00 hour cycle. Booking requests still submit the original UTC instant.

The wrapper runs with invoker privileges and retains the original function's
access checks, availability, ownership and match metadata. No booking, user,
facility setting, capacity or frequency policy is changed. Browser fixtures
cover both the new response and older deployments without the wrapper.

## Deployment and rollback

Apply `20261021211231_availability_local_times.sql`, then deploy the frontend.
The frontend falls back to the existing RPC only when PostgREST reports the new
function missing (`PGRST202`). Authentication and network failures never trigger
the fallback. Deploying the additive SQL first leaves existing clients working.

Rollback: restore the previous frontend deployment. If the additive function must
also be removed, run `drop function public.get_pitch_availability_local(uuid);`
after restoring the frontend. No data restoration or booking rewrite is needed.

Layer 065 is independent of the unreleased Community layer 064 and can be applied
directly after 063. Its production rollout was authorized on 2026-10-21 after
9 isolated database checks and desktop/mobile browser validation. Local tests
do not replace the read-only verification of the deployed function and frontend.
