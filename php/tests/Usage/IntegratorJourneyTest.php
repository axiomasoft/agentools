<?php

declare(strict_types=1);

namespace AgenTools\Tests\Usage;

use AgenTools\Action\ActionEvent;
use AgenTools\Action\ActionJournal;
use AgenTools\Action\ActionStatus;
use AgenTools\Action\Actor;
use AgenTools\Action\EffectRecord;
use AgenTools\Action\EffectStatus;
use AgenTools\Confirmation\ConfirmationFailure;
use AgenTools\Confirmation\GatePolicy;
use AgenTools\Confirmation\PolicyVerdict;
use AgenTools\Contracts\ToolPort;
use AgenTools\Effects\EffectApplier;
use AgenTools\Effects\EffectCommitter;
use AgenTools\Error\ErrorCategory;
use AgenTools\Error\ToolError;
use AgenTools\Error\ToolErrorCode;
use AgenTools\Error\ToolExecutionResult;
use AgenTools\Idempotency\DeduplicationPolicy;
use AgenTools\Idempotency\IdempotencyCoordinator;
use AgenTools\Idempotency\IdempotencyKey;
use AgenTools\Idempotency\ToolIdempotencyCapability;
use AgenTools\Idempotency\ToolIdempotencyCatalog;
use AgenTools\Schema\Canonicalizer;
use AgenTools\Scenario\ScenarioOutcome;
use AgenTools\Scenario\ScenarioRunner;
use AgenTools\TestKit\InMemoryDeduplicationStore;
use AgenTools\Tool\ActionProfile;
use AgenTools\Tool\ToolAnnotations;
use AgenTools\Tool\ToolDescriptor;
use PHPUnit\Framework\TestCase;

/** Journeys an external package can assemble from the SDK without a product slice. */
final class IntegratorJourneyTest extends TestCase
{
    /** Register one tool and run a scenario through to a completed step result. */
    public function testRegisteredToolRunsToASuccessfulResult(): void
    {
        $descriptor = $this->descriptor();
        $port = $this->registeredPort([$descriptor->name => $descriptor]);

        $result = (new ScenarioRunner())->run($this->scenario(), ['sku' => 'SKU-1'], $port, self::runKey());

        self::assertSame(ScenarioOutcome::Completed, $result->outcome);
        self::assertSame(['publish' => ['publication_id' => 'pub-1', 'sku' => 'SKU-1']], $result->stepResults);
        self::assertSame(1, $port->calls);
        self::assertSame([['sku' => 'SKU-1']], $port->arguments);
    }

    /** The same run key is one intent: the second run returns the stored result and does not call the tool again. */
    public function testReplayingAnIdempotencyKeyReturnsTheSameOutcome(): void
    {
        $descriptor = $this->descriptor();
        $port = $this->registeredPort([$descriptor->name => $descriptor]);
        $coordinator = $this->coordinator($port, 'tenant-1', 'action-1');

        $first = (new ScenarioRunner())->run($this->scenario(), ['sku' => 'SKU-1'], $coordinator, self::runKey());
        $replay = (new ScenarioRunner())->run($this->scenario(), ['sku' => 'SKU-1'], $coordinator, self::runKey());

        self::assertSame(ScenarioOutcome::Completed, $first->outcome);
        self::assertSame($first->stepResults, $replay->stepResults);
        self::assertSame(['publish' => ['publication_id' => 'pub-1', 'sku' => 'SKU-1']], $replay->stepResults);
        self::assertSame(1, $port->calls);
    }

    /** A write tool asks for confirmation; an allow commits and a later deny does not publish. */
    public function testConfirmationIsAcceptedAndThenDenied(): void
    {
        $descriptor = $this->descriptor();
        self::assertTrue($descriptor->actionProfile->requiresConfirmation());
        self::assertSame(PolicyVerdict::Ask, (new GatePolicy())->decide($descriptor->actionProfile));

        $host = new CatalogConfirmationHost($descriptor);
        $port = $this->registeredPort([$descriptor->name => $descriptor]);
        $arguments = ['sku' => 'SKU-1'];
        $preview = ['summary' => 'Publish catalog item', 'changes' => []];

        $prepared = $host->service->prepare('act-publish', $descriptor->name, $arguments, $preview);
        $accepted = $host->service->commit($prepared->value, $arguments);
        self::assertSame($prepared->value, $accepted->value);
        $published = $port->call($descriptor->name, $arguments, 'at1:catalog-run-1');
        self::assertSame(['publication_id' => 'pub-1', 'sku' => 'SKU-1'], $published->value);

        $host->allowCommit = false;
        $denied = $host->service->prepare('act-publish-denied', $descriptor->name, $arguments, $preview);
        try {
            $host->service->commit($denied->value, $arguments);
            self::fail('A denied confirmation was committed.');
        } catch (ConfirmationFailure $failure) {
            self::assertSame(ToolErrorCode::ConfirmationAuthorizationDenied->value, $failure->error->code);
            self::assertSame(ErrorCategory::PERMISSION, $failure->error->category);
        }
        $host->allowCommit = true;
        try {
            $host->service->commit($denied->value, $arguments);
            self::fail('A denied presentation must remain spent.');
        } catch (ConfirmationFailure $failure) {
            self::assertSame(ToolErrorCode::ConfirmationTokenSpent->value, $failure->error->code);
        }
        self::assertSame(1, $port->calls);
    }

    /** A commit without an idempotency key is a tool error, and the registered tool is not called. */
    public function testMissingIdempotencyKeyIsRejectedAsAToolError(): void
    {
        $descriptor = $this->descriptor();
        $port = $this->registeredPort([$descriptor->name => $descriptor]);
        $coordinator = $this->coordinator($port, 'tenant-1', 'action-1');

        $result = $coordinator->call($descriptor->name, ['sku' => 'SKU-1'], '');

        self::assertTrue($result->isError());
        self::assertInstanceOf(ToolError::class, $result->error);
        self::assertSame(ToolErrorCode::IdempotencyKeyMissing->value, $result->error->code);
        self::assertSame(ErrorCategory::VALIDATION, $result->error->category);
        self::assertFalse($result->error->retryable);
        self::assertSame(0, $port->calls);
    }

    /** Deduplication scope is tenant plus tool plus key, so two tenants do not replay each other's receipt. */
    public function testTenantsCannotObserveEachOthersResult(): void
    {
        $store = new InMemoryDeduplicationStore(self::policy());
        $port = new class implements ToolPort {
            public int $calls = 0;

            public function call(string $tool, array $arguments, string $idempotencyKey): ToolExecutionResult
            {
                $this->calls++;

                return ToolExecutionResult::success(['receipt' => 'r-' . $this->calls]);
            }
        };
        $catalog = new ToolIdempotencyCatalog(
            ['catalog_item_publish' => ToolIdempotencyCapability::NativeKey],
            ['catalog_item_publish' => 'write'],
        );
        $canonicalizer = new Canonicalizer();
        $tenantA = new IdempotencyCoordinator($store, $catalog, $port, $canonicalizer, 'tenant-a', 'action-a');
        $tenantB = new IdempotencyCoordinator($store, $catalog, $port, $canonicalizer, 'tenant-b', 'action-b');
        $arguments = ['sku' => 'SKU-1'];
        $key = 'at1:shared-key1';

        $firstA = $tenantA->call('catalog_item_publish', $arguments, $key);
        $firstB = $tenantB->call('catalog_item_publish', $arguments, $key);
        $replayA = $tenantA->call('catalog_item_publish', $arguments, $key);
        $replayB = $tenantB->call('catalog_item_publish', $arguments, $key);

        self::assertSame(['receipt' => 'r-1'], $firstA->value);
        self::assertSame(['receipt' => 'r-2'], $firstB->value);
        self::assertSame($firstA->value, $replayA->value);
        self::assertSame($firstB->value, $replayB->value);
        self::assertNotSame($firstA->value, $firstB->value);
        self::assertSame(2, $port->calls);
    }

    /** effect_failed returns the action to running, and a new effect id can then be confirmed. */
    public function testAFailedEffectCanBeRecoveredWithANewEffect(): void
    {
        $applier = new class implements EffectApplier {
            /** @var list<string> */
            public array $applied = [];

            public function apply(EffectRecord $effect): void
            {
                $this->applied[] = $effect->effectId;
            }
        };
        $journal = $this->startedJournal();
        $journal = (new EffectCommitter())->commit(
            $journal,
            $this->event(4, 3, 'effect_requested', ['effect_id' => 'export-1'], 1),
            $applier,
        );
        $journal = $journal->append($this->event(5, 4, 'effect_failed', ['effect_id' => 'export-1'], 1));

        self::assertSame(EffectStatus::Failed, $journal->state()->effects['export-1']->status);
        self::assertSame(ActionStatus::Running, $journal->state()->status);

        $journal = (new EffectCommitter())->commit(
            $journal,
            $this->event(6, 5, 'effect_requested', ['effect_id' => 'export-2'], 1),
            $applier,
        );
        $journal = $journal->append($this->event(7, 6, 'effect_confirmed', ['effect_id' => 'export-2'], 1));

        self::assertSame(EffectStatus::Failed, $journal->state()->effects['export-1']->status);
        self::assertSame(EffectStatus::Confirmed, $journal->state()->effects['export-2']->status);
        self::assertSame(ActionStatus::Running, $journal->state()->status);
        self::assertSame(['export-1', 'export-2'], $applier->applied);
    }

    private function descriptor(): ToolDescriptor
    {
        return new ToolDescriptor(
            'catalog_item_publish',
            "Purpose: Publishes one catalog item.\nCall when: The caller has a sku ready to publish.\nRequired arguments: sku\nExample: catalog_item_publish({\"sku\":\"SKU-1\"})",
            ['type' => 'object', 'properties' => ['sku' => ['type' => 'string']], 'required' => ['sku']],
            new ActionProfile('write', 'confirm', true),
            new ToolAnnotations(false, false, true, false),
            'Publish catalog item',
        );
    }

    /** @return array<string, mixed> */
    private function scenario(): array
    {
        return [
            'scenario_id' => 'publish_item',
            'spec_rev' => 'v1',
            'steps' => [[
                'id' => 'publish',
                'tool' => 'catalog_item_publish',
                'input_map' => ['sku' => '$ctx.sku'],
            ]],
        ];
    }

    private static function runKey(): IdempotencyKey
    {
        return new IdempotencyKey('at1:catalog-run-1');
    }

    private static function policy(): DeduplicationPolicy
    {
        return new DeduplicationPolicy(new \DateInterval('P1D'), new \DateInterval('PT0S'), new \DateInterval('PT0S'));
    }

    private function coordinator(ToolPort $port, string $tenantId, string $actionId): IdempotencyCoordinator
    {
        return new IdempotencyCoordinator(
            new InMemoryDeduplicationStore(self::policy()),
            new ToolIdempotencyCatalog(
                ['catalog_item_publish' => ToolIdempotencyCapability::NativeKey],
                ['catalog_item_publish' => 'write'],
            ),
            $port,
            new Canonicalizer(),
            $tenantId,
            $actionId,
        );
    }

    /**
     * @param array<string, ToolDescriptor> $registry
     * @return ToolPort&object{calls: int, arguments: list<array<string, mixed>>}
     */
    private function registeredPort(array $registry): ToolPort
    {
        return new class ($registry) implements ToolPort {
            public int $calls = 0;

            /** @var list<array<string, mixed>> */
            public array $arguments = [];

            /** @param array<string, ToolDescriptor> $registry */
            public function __construct(private readonly array $registry)
            {
            }

            public function call(string $tool, array $arguments, string $idempotencyKey): ToolExecutionResult
            {
                if (!isset($this->registry[$tool])) {
                    return ToolExecutionResult::failure(new ToolError(
                        'catalog.not_found.tool',
                        ErrorCategory::NOT_FOUND,
                        false,
                        'The tool is not registered.',
                    ));
                }
                $this->calls++;
                $this->arguments[] = $arguments;
                $sku = $arguments['sku'] ?? null;
                if (!is_string($sku)) {
                    throw new \InvalidArgumentException('sku must be a string.');
                }

                return ToolExecutionResult::success(['publication_id' => 'pub-1', 'sku' => $sku]);
            }
        };
    }

    private function startedJournal(): ActionJournal
    {
        $journal = new ActionJournal();
        foreach ([
            $this->event(1, 0, 'action_created'),
            $this->event(2, 1, 'epoch_started', [], 1),
            $this->event(3, 2, 'action_started'),
        ] as $event) {
            $journal = $journal->append($event);
        }

        return $journal;
    }

    /** @param array<string, mixed> $payload */
    private function event(int $seq, int $previous, string $kind, array $payload = [], ?int $epoch = null): ActionEvent
    {
        return new ActionEvent(
            "event-{$seq}",
            'action-1',
            $seq,
            $previous,
            '2026-08-03T09:14:22.118Z',
            new Actor('system', 'worker-1'),
            $kind,
            1,
            'v1',
            $payload,
            $epoch,
        );
    }
}
