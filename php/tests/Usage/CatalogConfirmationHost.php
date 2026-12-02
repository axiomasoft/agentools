<?php

declare(strict_types=1);

namespace AgenTools\Tests\Usage;

use AgenTools\Confirmation\ApprovalRequirement;
use AgenTools\Confirmation\AuthenticatedActor;
use AgenTools\Confirmation\AuthorizationContext;
use AgenTools\Confirmation\AuthorizationDecision;
use AgenTools\Confirmation\AuthorizationRequest;
use AgenTools\Confirmation\ConfirmationProtocol;
use AgenTools\Confirmation\ConfirmationRecord;
use AgenTools\Confirmation\ConfirmationService;
use AgenTools\Confirmation\KeyId;
use AgenTools\Confirmation\KeyState;
use AgenTools\Confirmation\ResolvedPolicy;
use AgenTools\Confirmation\SigningKey;
use AgenTools\Confirmation\TokenKeyProvider;
use AgenTools\Confirmation\TokenPurpose;
use AgenTools\Confirmation\VerificationKey;
use AgenTools\Contracts\ApprovalEvidenceReader;
use AgenTools\Contracts\AuthenticatedActorProvider;
use AgenTools\Contracts\AuthorizationContextResolver;
use AgenTools\Contracts\Clock;
use AgenTools\Contracts\ConfirmationAuthorizer;
use AgenTools\Contracts\ConfirmationPolicyResolver;
use AgenTools\Contracts\ConfirmationRecordStore;
use AgenTools\Contracts\ToolDescriptorRegistry;
use AgenTools\Schema\Canonicalizer;
use AgenTools\TestKit\InMemoryConfirmationTokenStore;
use AgenTools\Tool\ToolDescriptor;

/**
 * In-memory ports an external package supplies to ConfirmationService.
 * The host never decides by reading the token; it only answers the injected seams.
 */
final class CatalogConfirmationHost implements AuthenticatedActorProvider, AuthorizationContextResolver, ConfirmationPolicyResolver, ConfirmationRecordStore, ApprovalEvidenceReader, ConfirmationAuthorizer, ToolDescriptorRegistry, Clock, TokenKeyProvider
{
    public bool $allowCommit = true;

    private ?ConfirmationRecord $saved = null;

    public ConfirmationService $service;

    public function __construct(private readonly ToolDescriptor $tool)
    {
        $store = new InMemoryConfirmationTokenStore();
        $this->service = new ConfirmationService(
            new ConfirmationProtocol($this, $store, 'catalog-integrator', 'confirmation'),
            $this,
            $store,
            'catalog-integrator',
            'confirmation',
            $this,
            $this,
            $this,
            $this,
            $this,
            $this,
            $this,
            $this,
            new Canonicalizer(),
        );
    }

    public function now(): \DateTimeImmutable
    {
        return new \DateTimeImmutable('2026-09-19T10:00:00+00:00');
    }

    public function currentActor(): AuthenticatedActor
    {
        return new AuthenticatedActor('publisher-1', 'tenant-1');
    }

    public function resolveContext(AuthenticatedActor $actor, string $actionId, string $toolName): AuthorizationContext
    {
        return new AuthorizationContext($actor->tenantId, $actionId);
    }

    public function resolvePolicy(AuthenticatedActor $actor, AuthorizationContext $context, string $actionId, string $toolName): ResolvedPolicy
    {
        return new ResolvedPolicy(
            'catalog-publish',
            '1',
            $actor->id,
            ApprovalRequirement::none(),
            $this->now()->modify('+1 day'),
            300,
        );
    }

    public function descriptor(string $toolName): ?ToolDescriptor
    {
        return $toolName === $this->tool->name ? $this->tool : null;
    }

    public function save(ConfirmationRecord $record): void
    {
        $this->saved = $record;
    }

    public function load(string $proposalId, int $proposalVersion): ?ConfirmationRecord
    {
        if ($this->saved === null) {
            return null;
        }
        if ($this->saved->proposal->proposalId !== $proposalId || $this->saved->proposal->proposalVersion !== $proposalVersion) {
            return null;
        }

        return $this->saved;
    }

    public function read(ConfirmationRecord $record): ?\AgenTools\Confirmation\ApprovalEvidence
    {
        return null;
    }

    public function authorize(AuthorizationRequest $request): AuthorizationDecision
    {
        return $this->allowCommit ? AuthorizationDecision::allow() : AuthorizationDecision::deny();
    }

    public function signingKey(string $tenantId, TokenPurpose $purpose): SigningKey
    {
        return new SigningKey(new KeyId('catalog-v1'), 'HS256', str_repeat('k', 32));
    }

    public function verificationKey(string $tenantId, TokenPurpose $purpose, KeyId $kid): VerificationKey
    {
        return new VerificationKey($kid, 'HS256', str_repeat('k', 32), KeyState::Active);
    }
}
