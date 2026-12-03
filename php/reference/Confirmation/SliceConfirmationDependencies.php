<?php

declare(strict_types=1);

namespace AgenTools\Reference\Confirmation;

use AgenTools\Confirmation\AuthenticatedActor;
use AgenTools\Confirmation\ConfirmationProtocol;
use AgenTools\Confirmation\ConfirmationService;
use AgenTools\TestKit\InMemoryConfirmationTokenStore;
use AgenTools\Reference\Crypto\TenantTokenKeyProvider;
use AgenTools\Contracts\Clock;
use AgenTools\Reference\Adapters\RegistryToolPort;
use AgenTools\Schema\Canonicalizer;

final class SliceConfirmationDependencies
{
    public static function bundle(
        RegistryToolPort $tools,
        Clock $clock,
        string $tenantId,
        string $principalId,
        string $resourceId,
        Canonicalizer $canonicalizer,
        string $secret = 'slice-reference-secret',
    ): SliceConfirmationBundle {
        $keys = new TenantTokenKeyProvider($tenantId, $secret);
        $store = new InMemoryConfirmationTokenStore();
        $issuer = 'agentools';
        $audience = 'confirmation';
        $protocol = new ConfirmationProtocol($keys, $store, $issuer, $audience);
        $records = new InMemoryConfirmationRecordStore();

        $service = new ConfirmationService(
            $protocol,
            $keys,
            $store,
            $issuer,
            $audience,
            new FixedActorProvider(new AuthenticatedActor($principalId, $tenantId)),
            $clock,
            new RegistryToolDescriptorRegistry($tools),
            new FixedAuthorizationContext($tenantId, $resourceId),
            new FixedConfirmationPolicy($principalId),
            $records,
            new NullApprovalEvidenceReader(),
            new AllowConfirmationAuthorizer(),
            $canonicalizer,
        );

        return new SliceConfirmationBundle($service, $protocol);
    }

    public static function service(
        RegistryToolPort $tools,
        Clock $clock,
        string $tenantId,
        string $principalId,
        string $resourceId,
        Canonicalizer $canonicalizer,
        string $secret = 'slice-reference-secret',
    ): ConfirmationService {
        return self::bundle($tools, $clock, $tenantId, $principalId, $resourceId, $canonicalizer, $secret)->service;
    }
}
