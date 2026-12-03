<?php

declare(strict_types=1);

namespace AgenTools\Tests\Reference\Adapters;

use AgenTools\Error\ErrorCategory;
use AgenTools\Error\ToolError;
use AgenTools\Error\ToolExecutionException;
use AgenTools\Error\ToolExecutionResult;
use AgenTools\Reference\Adapters\RegistryToolPort;
use AgenTools\Tool\ToolDescriptor;
use PHPUnit\Framework\TestCase;

final class RegistryToolPortTest extends TestCase
{
    /** INT-002 §2.2; discover and invoke succeed for permitted tools. */
    public function testItDiscoversAndInvokesPermittedTools(): void
    {
        $port = new RegistryToolPort();
        $port->register($this->descriptor(['demo.read']), static fn (): ToolExecutionResult => ToolExecutionResult::success(['ok' => true]));
        $port->bindSubject($this->principals(), $this->authorization(['demo.read']));

        self::assertCount(1, $port->discover());
        $result = $port->call('demo_read_note', [], 'idem-1');

        self::assertFalse($result->isError());
        self::assertSame(['ok' => true], $result->value);
    }

    public function testUnrestrictedToolsRequireExplicitRegistration(): void
    {
        $port = new RegistryToolPort();
        $handler = static fn (): ToolExecutionResult => ToolExecutionResult::success(['ok' => true]);
        $port->register($this->descriptor([]), $handler);
        $port->bindSubject($this->principals(), $this->authorization([]));
        self::assertSame([], $port->discover());
        self::assertSame('agentools.permission.tool_not_allowed', $port->call('demo_read_note', [], 'idem')->error?->code);

        $port->register($this->descriptor([]), $handler, allowWithoutPermissions: true);
        self::assertCount(1, $port->discover());
        self::assertSame(['ok' => true], $port->call('demo_read_note', [], 'idem')->value);
    }

    /** Negative 2/4: tools outside the permission set are absent from the catalog. */
    public function testItHidesToolsFromCatalogWhenPermissionMissing(): void
    {
        $port = new RegistryToolPort();
        $port->register($this->descriptor(['demo.write']), static fn (): ToolExecutionResult => ToolExecutionResult::success([]));
        $port->bindSubject($this->principals(), $this->authorization(['demo.read']));

        self::assertSame([], $port->discover());
    }

    /** Negative 3/4: direct invoke is rejected even when the tool name is known. */
    public function testItRejectsDirectInvokeWithoutPermission(): void
    {
        $port = new RegistryToolPort();
        $port->register($this->descriptor(['demo.write']), static fn (): ToolExecutionResult => ToolExecutionResult::success([]));
        $port->bindSubject($this->principals(), $this->authorization(['demo.read']));

        $result = $port->call('demo_read_note', [], 'idem-2');

        self::assertTrue($result->isError());
        self::assertSame('agentools.permission.tool_not_allowed', $result->error?->code);
    }

    /** INT-002 §2.2; subject binding is mandatory before invocation. */
    public function testItRejectsInvocationWithoutSubject(): void
    {
        $port = new RegistryToolPort();
        $port->register($this->descriptor(['demo.read']), static fn (): ToolExecutionResult => ToolExecutionResult::success([]));

        $result = $port->call('demo_read_note', [], 'idem-3');

        self::assertTrue($result->isError());
        self::assertSame('agentools.permission.missing_subject', $result->error?->code);
    }

    /** IDE-23, IDE-24; a typed tool-execution exception from the handler is returned as a failure result. */
    public function testItReturnsThrownToolExecutionErrorsAsResults(): void
    {
        $port = new RegistryToolPort();
        $port->register($this->descriptor(['demo.read']), static function (): ToolExecutionResult {
            throw new ToolExecutionException(new ToolError('acme.not_found.note', ErrorCategory::NOT_FOUND, false, 'Note not found.'));
        });
        $port->bindSubject($this->principals(), $this->authorization(['demo.read']));

        $result = $port->call('demo_read_note', [], 'idem-4');

        self::assertTrue($result->isError());
        self::assertSame('acme.not_found.note', $result->error?->code);
    }

    /** HRD-18; an unknown handler failure propagates so the coordinator keeps the lease. */
    public function testItPropagatesUnexpectedHandlerFailures(): void
    {
        $port = new RegistryToolPort();
        $port->register($this->descriptor(['demo.read']), static function (): ToolExecutionResult {
            throw new \RuntimeException('upstream timeout');
        });
        $port->bindSubject($this->principals(), $this->authorization(['demo.read']));

        $this->expectException(\RuntimeException::class);
        $this->expectExceptionMessage('upstream timeout');

        $port->call('demo_read_note', [], 'idem-5');
    }

    /**
     * @param list<string> $permissionsHint
     */
    private function descriptor(array $permissionsHint): ToolDescriptor
    {
        return ToolDescriptor::fromArray([
            'name' => 'demo_read_note',
            'description' => "Purpose: Reads a note.\nCall when: A note id is known.\nRequired arguments: note_id\nExample: demo_read_note({\"note_id\":\"n-1\"})",
            'inputSchema' => ['type' => 'object', 'properties' => ['note_id' => ['type' => 'string']]],
            'annotations' => [
                'readOnlyHint' => true,
                'destructiveHint' => false,
                'idempotentHint' => true,
                'openWorldHint' => false,
            ],
            '_meta' => ['dev.agentools/action' => [
                'side_effect' => 'read',
                'permissions_hint' => $permissionsHint,
            ]],
        ]);
    }

    /** @return array<string, mixed> */
    private function principals(): array
    {
        return [
            'initiator' => ['id' => 'user-1'],
            'agent' => ['id' => 'agent-9'],
        ];
    }

    /**
     * @param list<string> $permissions
     *
     * @return array<string, mixed>
     */
    private function authorization(array $permissions): array
    {
        return [
            'resource' => 'tenant-a',
            'tool' => 'demo_read_note',
            'permissions' => $permissions,
        ];
    }
}
