import asyncio
import json

from test_elements import client


def test_menu_hints_follow_current_app_and_never_include_focus():
    async def run():
        async with client() as (_, session):

            async def report(**data):
                await session.receive(json.dumps({"type": "client.state", "data": data}))

            await report(menu_shortcuts=["New=cmd+n", None, ""], ax_focus={"title": "Private"})
            brain = session.brain(planning=True)
            brain._refresh_menu()
            brain._refresh_menu()
            assert str(brain.hints).count("New=cmd+n") == 1
            assert "Private" not in str(brain.hints)
            await report(frontmost_app="Other")
            brain._refresh_menu()
            assert "New=cmd+n" not in str(brain.hints)

    asyncio.run(run())
