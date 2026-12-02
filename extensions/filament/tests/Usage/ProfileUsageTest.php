<?php

declare(strict_types=1);

namespace AgenToolsPlatform\Filament\Tests\Usage;

use AgenToolsPlatform\Filament\InspectionFailure;
use AgenToolsPlatform\Filament\Profiles\Admin;
use AgenToolsPlatform\Filament\Profiles\Bindings;
use AgenToolsPlatform\Filament\Profiles\Operation;
use AgenToolsPlatform\Filament\Profiles\Request;
use AgenToolsPlatform\Filament\Tests\Fixture;
use AgenToolsPlatform\Filament\Tests\ProfileFixture;
use AgenToolsPlatform\Postgres\Profiles\Schema;
use AgenToolsPlatform\Postgres\Runtime\Connection;
use PHPUnit\Framework\TestCase;

/** Host usage: a bound profile repository can be read; a missing binding cannot write. */
final class ProfileUsageTest extends TestCase
{
    public function testBoundReadAndMissingBindingDoesNotWrite(): void
    {
        $bound = new ProfileFixture();
        try {
            $manifest = $bound->merge->bundle();
            $bound->publish($manifest);
            $journey = $bound->base->runtime->current();
            $before = self::profileRows($journey);
            $view = $bound->call(Operation::Inspect, $manifest);
            self::assertSame('ok', $view->code);
            self::assertSame('published', $view->fields['state']);
            self::assertSame($manifest->bundle->toArray(), $view->fields['bundle']);
            self::assertSame(3, $view->fields['revision']);
            $again = $bound->call(Operation::Inspect, $manifest);
            self::assertSame($view->fields, $again->fields);
            self::assertSame($before, self::profileRows($journey));
            self::assertSame(0, $journey->count('example_owner_writes'));
        } finally {
            $bound->close();
        }

        $missing = new Fixture();
        try {
            $runtime = $missing->runtime;
            Schema::install($runtime->database->pdo, $runtime->schema);
            $journey = $runtime->current();
            $before = self::profileRows($journey);
            self::assertSame(0, $before['profile_bundles']);
            try {
                $runtime->app->make(Admin::class)->execute(new Request(Operation::Draft, 'missing-profile'));
                self::fail('Missing profile binding must refuse before any write');
            } catch (InspectionFailure $error) {
                self::assertSame('host_profiles_required', $error->reason);
            }
            self::assertFalse($runtime->app->resolved(Admin::class));
            self::assertFalse($runtime->app->resolved(Bindings::class));
            if (class_exists(\Filament\Pages\Page::class)) {
                \Illuminate\Container\Container::setInstance($runtime->app);
                $page = new \AgenToolsPlatform\Filament\Pages\Profiles();
                $page->target = 'missing-profile';
                $page->reason = 'reason:missing';
                $page->manifest = '{"sql":"UPDATE profile_bundles SET state=published"}';
                $page->draft();
                $page->publish();
                $data = (new \ReflectionMethod($page, 'getViewData'))->invoke($page);
                self::assertIsArray($data);
                self::assertInstanceOf(\AgenToolsPlatform\Filament\Profiles\Result::class, $data['result']);
                self::assertSame('unavailable', $data['result']->code);
                self::assertSame([], $data['result']->fields);
                self::assertSame('unavailable', $data['feedback']);
            }
            self::assertSame($before, self::profileRows($journey));
            self::assertSame(0, $journey->count('example_owner_writes'));
            self::assertSame(0, $journey->count('write_provider'));
        } finally {
            \Illuminate\Container\Container::setInstance(null);
            $missing->close();
        }
    }

    /**
     * @return array<string,int>
     */
    private static function profileRows(\AgenToolsPlatform\Conformance\WriteJourney\Journey $journey): array
    {
        $counts = [];
        foreach (['profile_bundles', 'profile_assignments', 'profile_session_versions', 'profile_session_heads', 'profile_commands'] as $table) {
            $row = $journey->db->row('SELECT count(*) AS total FROM '.$journey->db->table($table));
            $counts[$table] = $row === null ? 0 : Connection::number($row, 'total');
        }
        return $counts;
    }
}
