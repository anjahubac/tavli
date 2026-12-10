/// Local rollout guards for persisting catalog links in recipe rows.
///
/// Opened in build 1.0.2+3, the agreed floor (team decision 2026-12-10, see
/// specs/018-ingredient-catalog/link-rollout-plan.md): every syncing device
/// updates to this build or later after its old outbox has drained. Tests
/// pass `const RecipeLinkRollout()` to check the closed behavior.
final class RecipeLinkRollout {
  const RecipeLinkRollout({
    this.allDevicesAtCompatibleBuild = false,
    this.oldOutboxesDrained = false,
  });

  final bool allDevicesAtCompatibleBuild;
  final bool oldOutboxesDrained;

  bool get enabled => allDevicesAtCompatibleBuild && oldOutboxesDrained;
}

const recipeLinkRollout = RecipeLinkRollout(
  allDevicesAtCompatibleBuild: true,
  oldOutboxesDrained: true,
);
