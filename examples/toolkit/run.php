<?php

declare(strict_types=1);

use AgenTools\Confirmation\ApprovalRequirement;
use AgenTools\Confirmation\AuthenticatedActor;
use AgenTools\Confirmation\AuthorizationContext;
use AgenTools\Confirmation\AuthorizationDecision;
use AgenTools\Confirmation\AuthorizationRequest;
use AgenTools\Confirmation\ConfirmationProtocol;
use AgenTools\Confirmation\ConfirmationRecord;
use AgenTools\Confirmation\ConfirmationService;
use AgenTools\Confirmation\GatePolicy;
use AgenTools\Confirmation\KeyId;
use AgenTools\Confirmation\PolicyVerdict;
use AgenTools\Confirmation\ResolvedPolicy;
use AgenTools\Confirmation\SigningKey;
use AgenTools\Contracts\ApprovalEvidenceReader;
use AgenTools\Contracts\AuthenticatedActorProvider;
use AgenTools\Contracts\AuthorizationContextResolver;
use AgenTools\Contracts\Clock;
use AgenTools\Contracts\ConfirmationAuthorizer;
use AgenTools\Contracts\ConfirmationPolicyResolver;
use AgenTools\Contracts\ConfirmationRecordStore;
use AgenTools\Contracts\ToolDescriptorRegistry;
use AgenTools\Contracts\ToolPort;
use AgenTools\Error\ToolExecutionResult;
use AgenTools\Idempotency\DeduplicationPolicy;
use AgenTools\Idempotency\IdempotencyCoordinator;
use AgenTools\Idempotency\IdempotencyKey;
use AgenTools\Idempotency\ToolIdempotencyCapability;
use AgenTools\Idempotency\ToolIdempotencyCatalog;
use AgenTools\Scenario\ScenarioOutcome;
use AgenTools\Scenario\ScenarioRunner;
use AgenTools\Schema\Canonicalizer;
use AgenTools\TestKit\FixedClock;
use AgenTools\TestKit\InMemoryConfirmationTokenStore;
use AgenTools\TestKit\InMemoryDeduplicationStore;
use AgenTools\TestKit\StaticTokenKeyProvider;
use AgenTools\Tool\ActionProfile;
use AgenTools\Tool\ToolAnnotations;
use AgenTools\Tool\ToolDescriptor;

/*
 * Copyable integrator host. The package owns the tool and the confirmation
 * ports. The SDK scenario runner does not apply the confirmation gate, so the
 * host holds the write until ConfirmationService::commit accepts it.
 */

$autoload = dirname(__DIR__, 2) . '/php/vendor/autoload.php';
if (!is_file($autoload)) {
    fwrite(STDERR, "php/vendor/autoload.php not found\n");
    exit(1);
}
require $autoload;

final class LabelPin implements ToolPort
{
    /** @var list<string> */
    public array $pins = [];

    public int $executions = 0;

    public function call(string $tool, array $arguments, string $idempotencyKey): ToolExecutionResult
    {
        $text = $arguments['text'] ?? null;
        if ($tool !== 'label_pin' || !is_string($text) || $text === '') {
            throw new InvalidArgumentException('label_pin requires a non-empty text argument.');
        }
        $this->executions++;
        $this->pins[] = $text;

        return ToolExecutionResult::success(['text' => $text, 'pinned' => true]);
    }
}

final class LabelPinPorts implements
    AuthenticatedActorProvider,
    ApprovalEvidenceReader,
    AuthorizationContextResolver,
    ConfirmationAuthorizer,
    ConfirmationPolicyResolver,
    ConfirmationRecordStore,
    ToolDescriptorRegistry
{
    /** @var array<string, ConfirmationRecord> */
    private array $records = [];

    public function __construct(
        private ToolDescriptor $descriptor,
        private Clock $clock,
        private string $tenantId,
        private string $actorId,
    ) {
    }

    public function currentActor(): AuthenticatedActor
    {
        return new AuthenticatedActor($this->actorId, $this->tenantId, ['operator']);
    }

    public function descriptor(string $toolName): ?ToolDescriptor
    {
        return $toolName === $this->descriptor->name ? $this->descriptor : null;
    }

    public function resolveContext(AuthenticatedActor $actor, string $actionId, string $toolName): AuthorizationContext
    {
        return new AuthorizationContext($actor->tenantId, 'label-board', ['channel' => 'cli'], ['side_effect' => 'write']);
    }

    public function resolvePolicy(
        AuthenticatedActor $actor,
        AuthorizationContext $context,
        string $actionId,
        string $toolName,
    ): ?ResolvedPolicy {
        if ($actor->tenantId !== $this->tenantId || $context->tenantId !== $this->tenantId || $toolName !== $this->descriptor->name) {
            return null;
        }

        return new ResolvedPolicy(
            'label-pin-policy',
            '1',
            $this->actorId,
            ApprovalRequirement::none(),
            $this->clock->now()->modify('+1 day'),
        );
    }

    public function save(ConfirmationRecord $record): void
    {
        $this->records[$record->proposal->proposalId . ':' . $record->proposal->proposalVersion] = $record;
    }

    public function load(string $proposalId, int $proposalVersion): ?ConfirmationRecord
    {
        return $this->records[$proposalId . ':' . $proposalVersion] ?? null;
    }

    public function read(ConfirmationRecord $record): ?\AgenTools\Confirmation\ApprovalEvidence
    {
        return null;
    }

    public function authorize(AuthorizationRequest $request): AuthorizationDecision
    {
        if ($request->actor->id === $this->actorId
            && $request->tenantId === $this->tenantId
            && $request->toolName === $this->descriptor->name) {
            return AuthorizationDecision::allow();
        }

        return AuthorizationDecision::deny();
    }
}

function fail(string $message): never
{
    fwrite(STDERR, $message . "\n");
    exit(1);
}

function descriptor(): ToolDescriptor
{
    $description = <<<'TXT'
Purpose: Pin a short label on an in-memory board.
Call when: An operator has accepted one label and it should stay visible.
Required arguments: text, a non-empty string.
Example: {"text":"north-shelf"}
TXT;

    return new ToolDescriptor(
        'label_pin',
        $description,
        [
            'type' => 'object',
            'additionalProperties' => false,
            'properties' => ['text' => ['type' => 'string', 'minLength' => 1]],
            'required' => ['text'],
        ],
        new ActionProfile('write', 'confirm', true),
        new ToolAnnotations(false, false, true, false),
        'Pin label',
    );
}

$tool = new LabelPin();
$descriptor = descriptor();
$verdict = (new GatePolicy())->decide($descriptor->actionProfile);
if ($verdict !== PolicyVerdict::Ask) {
    fail('label_pin must require confirmation before it runs');
}

$arguments = ['text' => 'north-shelf'];
$actionId = 'act-label-pin';
$tenantId = 'tenant-1';
$actorId = 'operator-1';
$clock = new FixedClock(new DateTimeImmutable('2026-09-19T10:00:00+00:00'));
$ports = new LabelPinPorts($descriptor, $clock, $tenantId, $actorId);
$signing = new SigningKey(new KeyId('toolkit-k1'), 'HS256', str_repeat('k', 32));
$keys = new StaticTokenKeyProvider($signing);
$confirmationStore = new InMemoryConfirmationTokenStore();
$issuer = 'toolkit-host';
$audience = 'confirmation';
$service = new ConfirmationService(
    new ConfirmationProtocol($keys, $confirmationStore, $issuer, $audience),
    $keys,
    $confirmationStore,
    $issuer,
    $audience,
    $ports,
    $clock,
    $ports,
    $ports,
    $ports,
    $ports,
    $ports,
    $ports,
    new Canonicalizer(),
);

if ($tool->executions !== 0) {
    fail('confirmation-required call executed the tool');
}

$preview = ['summary' => 'Pin label north-shelf', 'changes' => []];
$prepared = $service->prepare($actionId, $descriptor->name, $arguments, $preview);
$accepted = $service->commit($prepared->value, $arguments);
if ($accepted->value !== $prepared->value || $accepted->toolName !== 'label_pin') {
    fail('accepted confirmation does not match the prepared call');
}
if ($tool->executions !== 0 || $tool->pins !== []) {
    fail('accepting confirmation executed the tool');
}

$coordinator = new IdempotencyCoordinator(
    new InMemoryDeduplicationStore(new DeduplicationPolicy(new DateInterval('P1D'), new DateInterval('PT0S'), new DateInterval('PT0S'))),
    new ToolIdempotencyCatalog(
        ['label_pin' => ToolIdempotencyCapability::NativeKey],
        ['label_pin' => 'write'],
    ),
    $tool,
    new Canonicalizer(),
    $tenantId,
    $actionId,
);
$scenario = [
    'scenario_id' => 'pin_label',
    'spec_rev' => '2026-09',
    'steps' => [[
        'id' => 'pin',
        'tool' => 'label_pin',
        'input_map' => ['text' => '$ctx.text'],
    ]],
];
$context = ['text' => 'north-shelf'];
$runKey = new IdempotencyKey('at1:toolkit-label-0001');

$first = (new ScenarioRunner())->run($scenario, $context, $coordinator, $runKey);
$replay = (new ScenarioRunner())->run($scenario, $context, $coordinator, $runKey);
$expected = ['text' => 'north-shelf', 'pinned' => true];

if ($first->outcome !== ScenarioOutcome::Completed || $replay->outcome !== ScenarioOutcome::Completed) {
    fail('scenario did not complete on the original run and the idempotent replay');
}
if (($first->stepResults['pin'] ?? null) !== $expected || $replay->stepResults !== $first->stepResults) {
    fail('replay result does not match the successful pin');
}
if ($tool->executions !== 1 || $tool->pins !== ['north-shelf']) {
    fail('idempotent replay executed the tool more than once');
}

fwrite(STDOUT, "confirmation=ask\n");
fwrite(STDOUT, "accepted=label_pin\n");
fwrite(STDOUT, 'scenario=' . $first->outcome->value . "\n");
fwrite(STDOUT, 'replay=' . $replay->outcome->value . "\n");
fwrite(STDOUT, "executions=1\n");
fwrite(STDOUT, "ok\n");
exit(0);
