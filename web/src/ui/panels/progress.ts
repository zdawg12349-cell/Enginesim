// Progression: daily reward streak, today's three challenges, achievements,
// horsepower milestones, playtime and offline (dyno rental) earnings. All
// rewards are granted by the game rules (Economy); this panel shows them and
// claims them.

import * as Progression from "../../data/progression";
import type { Profile } from "../../game/profile";
import { bar, button, caption, card, clear, h, heading, muted, pill, setEnabled, stat } from "../dom";
import * as Fmt from "../fmt";
import { type Ctx, type Panel, scrolling, set } from "../panel";
import { colors } from "../theme";

export interface ChallengeView {
  challenge: Progression.Challenge;
  progress: number;
  completed: boolean;
  claimed: boolean;
}

/** Today's challenges with progress. */
export function challenges(profile: Profile, now: number): ChallengeView[] {
  const today = Progression.dayNumber(now);
  const c = profile.challenges;
  const current = c.day === today;
  return Progression.dailyChallenges(today).map((challenge) => ({
    challenge,
    progress: current ? c.progress[challenge.id] ?? 0 : 0,
    completed: current && c.completed[challenge.id] === true,
    claimed: current && c.claimed[challenge.id] === true,
  }));
}

/** Number of rewards waiting to be claimed (navigation badge). */
export function claimable(profile: Profile, now: number): number {
  let n = Progression.dailyStatus(profile, now).canClaim ? 1 : 0;
  for (const item of challenges(profile, now)) if (item.completed && !item.claimed) n += 1;
  return n;
}

export function create(ctx: Ctx): Panel {
  const { root, body } = scrolling("progress");
  const state = ctx.state;
  let resetLabel: HTMLElement | undefined;
  let day = -1;

  const refresh = (): void => {
    clear(body);
    const profile = state.profile;
    const now = state.now();
    day = Progression.dayNumber(now);
    const stats = profile.stats;
    const units = ctx.units();

    // Daily reward.
    const status = Progression.dailyStatus(profile, now);
    const reward = heading(Fmt.money(status.reward), "big");
    reward.style.color = colors.good;
    const claim = button(status.canClaim ? "Claim" : "Claimed today", () => ctx.request("ClaimDaily"), "primary", { name: "ClaimDaily" });
    if (!status.canClaim) setEnabled(claim, false, "Already claimed today.");
    resetLabel = muted(`Resets in ${Fmt.duration(status.secondsUntilReset)} (midnight UTC)`);
    body.appendChild(
      card(
        { name: "Daily" },
        caption("DAILY REWARD"),
        reward,
        muted(`Day ${status.nextStreak} of your streak. Rewards grow for 7 days in a row.`),
        h("div", { class: "button-row" }, claim),
        resetLabel,
      ),
    );

    // Challenges.
    const list = card({ name: "Challenges" }, caption("TODAY'S CHALLENGES"));
    for (const item of challenges(profile, now)) {
      const c = item.challenge;
      const row = h("div", { class: "challenge", name: `Challenge_${c.id}` }, stat(c.text, Fmt.money(c.reward), colors.good));
      if (c.kind === "counter") {
        row.appendChild(bar(item.progress / Math.max(c.target, 1), colors.accent, 6).el);
        row.appendChild(muted(`${Math.min(item.progress, c.target)} / ${c.target}`));
      }
      if (item.claimed) row.appendChild(pill("Claimed", colors.faint));
      else if (item.completed) row.appendChild(button(`Claim ${Fmt.money(c.reward)}`, () => ctx.request("ClaimChallenge", { id: c.id }), "good", { name: "Claim" }));
      list.appendChild(row);
    }
    body.appendChild(list);

    // Milestones.
    const best = stats.bestHp;
    const milestones = card({ name: "Milestones" }, caption("HORSEPOWER MILESTONES"), stat("Your best", Fmt.power(best, units), colors.accent));
    let nextShown = false;
    for (const hp of Progression.HP_MILESTONES) {
      const reached = best >= hp;
      if (!reached && nextShown) continue;
      milestones.appendChild(stat(`${reached ? "✓" : "→"} ${hp} hp`, Fmt.money(Progression.milestoneReward(hp)), reached ? colors.good : undefined));
      if (!reached) {
        nextShown = true;
        milestones.appendChild(bar(best / hp, colors.accent, 6).el);
      }
    }
    body.appendChild(milestones);

    // Achievements.
    const unlocked = Progression.ACHIEVEMENTS.filter((a) => profile.achievements[a.id]).length;
    const achievements = card({ name: "Achievements" }, caption(`ACHIEVEMENTS (${unlocked} / ${Progression.ACHIEVEMENTS.length})`));
    for (const a of Progression.ACHIEVEMENTS) {
      const done = profile.achievements[a.id] === true;
      const row = h("div", { class: "achievement" + (done ? " done" : ""), name: `Achievement_${a.id}` }, stat(`${done ? "★" : "☆"} ${a.name}`, Fmt.money(a.reward), done ? colors.accent : colors.muted), muted(a.description));
      if (!done && a.target > 1) {
        const value = (stats as Record<string, number>)[a.stat] ?? 0;
        row.appendChild(bar(value / a.target, colors.info, 4).el);
      }
      achievements.appendChild(row);
    }
    body.appendChild(achievements);

    // Passive income.
    body.appendChild(
      card(
        { name: "Income" },
        caption("PLAYTIME & OFFLINE"),
        stat("Playtime bonus", `${Fmt.money(Progression.PLAYTIME_REWARD)} every ${Math.round(Progression.PLAYTIME_INTERVAL / 60)} min`),
        stat("Dyno rental while away", `${Fmt.money(Progression.offlineRatePerHour(best))} / hour`),
        muted(`Paid when you come back (at least ${Math.round(Progression.OFFLINE_MIN_SECONDS / 60)} min away, up to ${Progression.OFFLINE_CAP_SECONDS / 3600} hours). The rate grows with your best dyno result.`),
      ),
    );

    // Stats.
    body.appendChild(
      card(
        { name: "Stats" },
        caption("STATS"),
        stat("Engine starts", Fmt.thousands(stats.starts)),
        stat("Dyno runs", Fmt.thousands(stats.dynoRuns)),
        stat("Builds completed", Fmt.thousands(stats.buildsCompleted)),
        stat("Parts installed", Fmt.thousands(stats.partsInstalled)),
        stat("Engines owned", Fmt.thousands(stats.enginesOwned)),
        stat("Engine failures", Fmt.thousands(stats.failures)),
        stat("Repairs", Fmt.thousands(stats.repairs)),
        stat("Best NA", Fmt.power(stats.bestHpNA, units)),
        stat("Best stock block", Fmt.power(stats.bestHpStock, units)),
        stat("Best diesel torque", Fmt.torque(stats.bestTorqueDiesel, units)),
        stat("Highest boost", Fmt.boost(stats.maxBoost, units)),
        stat("Money earned", Fmt.money(stats.moneyEarned)),
        stat("Time in the workshop", Fmt.duration(stats.playtime)),
      ),
    );
  };

  const panel: Panel = {
    id: "progress",
    title: "Progress",
    el: root,
    refresh,
    step: () => {
      const now = state.now();
      if (Progression.dayNumber(now) !== day) {
        refresh();
        return;
      }
      if (resetLabel) resetLabel.textContent = `Resets in ${Fmt.duration(Progression.dailyStatus(state.profile, now).secondsUntilReset)} (midnight UTC)`;
    },
    watches: set("daily", "challenges", "achievements", "stats", "money", "settings"),
  };
  return panel;
}
