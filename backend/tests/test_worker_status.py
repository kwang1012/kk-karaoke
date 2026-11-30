"""Status reads do not contact the worker; heartbeat expiry and task transitions stay visible."""
import json
from types import SimpleNamespace
from unittest.mock import MagicMock

import redis

from services import admin, worker_status as status


def test_snapshot_combines_workers_and_queue_without_celery(monkeypatch):
    broker = MagicMock()
    broker.scan_iter.return_value = [b'a', b'b', b'expired']
    broker.pipeline.return_value.execute.return_value = [
        json.dumps({'worker': 'one', 'active': [{'id': 'running'}], 'reserved': []}),
        json.dumps({'worker': 'two', 'active': [], 'reserved': [{'id': 'received'}]}),
        None,
        [json.dumps({'headers': {'id': 'queued', 'task': 'extract_melody', 'argsrepr': "['song']"}}), b'bad'], 4,
    ]
    monkeypatch.setattr(status, 'broker', broker)
    result = admin.worker_status()
    assert result['online'] and result['workers'] == ['one', 'two']
    assert result['active'] == [{'id': 'running', 'worker': 'one'}]
    assert result['reserved'] == [{'id': 'received', 'worker': 'two'}]
    assert result['waiting'] == 4 and result['queued'][0]['id'] == 'queued'
    assert broker.pipeline.return_value.execute.call_count == 1


def test_expired_heartbeats_are_offline_but_queue_is_still_reported(monkeypatch):
    broker = MagicMock()
    broker.scan_iter.return_value = []
    broker.pipeline.return_value.execute.return_value = [[], 3]
    monkeypatch.setattr(status, 'broker', broker)
    result = admin.worker_status()
    assert not result['online'] and result['workers'] == []
    assert result['waiting'] == 3


def test_task_transitions_publish_active_snapshot_without_redis_in_task(monkeypatch):
    broker = MagicMock()
    monkeypatch.setattr(status, 'broker', broker)
    monkeypatch.setattr(status, '_name', 'worker')
    monkeypatch.setattr(status, '_key', 'heartbeat-key')
    monkeypatch.setattr(status, '_active', {})
    monkeypatch.setattr(status, '_reserved', {})
    request = SimpleNamespace(id='job', name='extract_melody', args=['song'])
    status.received(request=request)
    assert status._reserved['job']['name'] == 'extract_melody'
    status.running(task_id='job', task=request, args=['song'])
    assert status._reserved == {} and 'job' in status._active
    broker.set.assert_not_called()  # task signals only update memory and wake the publisher
    status.publish()
    args, kwargs = broker.set.call_args
    assert args[0] == 'heartbeat-key' and kwargs['ex'] == 20
    assert json.loads(args[1])['active'][0]['id'] == 'job'
    status.finished(task_id='job')
    status.publish()
    assert json.loads(broker.set.call_args.args[1])['active'] == []
    status.received(request=request)
    status.revoked(request=request)
    assert not status._reserved


def test_redis_outage_is_reported_without_leaking_connection_details(monkeypatch):
    monkeypatch.setattr(status, 'snapshot', MagicMock(side_effect=redis.ConnectionError('private connection details')))
    result = admin.worker_status()
    assert not result['online']
    assert result['error'] == 'Redis unavailable: ConnectionError'


def test_a_task_held_twice_is_listed_once_and_songs_are_named(monkeypatch):
    track = {'id': 'song', 'name': 'Title', 'artists': [{'id': 'a', 'name': 'Artist'}]}
    broker = MagicMock()
    broker.scan_iter.return_value = [b'a']
    broker.pipeline.return_value.execute.return_value = [
        json.dumps({'worker': 'w', 'active': [{'id': 'same', 'name': 'process_request'}],
                    'reserved': [{'id': 'same', 'name': 'process_request'}, {'id': 'other', 'name': 'retry_lyrics'}]}),
        [json.dumps({'headers': {'id': 'same', 'task': 'process_request', 'argsrepr': repr([track])}}),
         json.dumps({'headers': {'id': 'q', 'task': 'process_request', 'argsrepr': repr([track])}})], 2,
    ]
    monkeypatch.setattr(status, 'broker', broker)
    result = status.snapshot()
    assert [t['id'] for t in result['reserved']] == ['other']
    assert [t['id'] for t in result['queued']] == ['q']
    assert result['queued'][0]['title'] == 'Title' and result['queued'][0]['artists'] == ['Artist']


def test_truncated_queue_arguments_still_give_a_title():
    assert status.describe_repr("[{'id': 'x', 'name': 'Half a song', 'artists': [{'id': 'UC...") == {'title': 'Half a song'}


def test_progress_is_reported_for_running_tasks_only(monkeypatch):
    monkeypatch.setattr(status, '_active', {'job': {'id': 'job'}})
    monkeypatch.setattr(status, '_changed', MagicMock())
    status.report('job', {'vocals': 'running'}, 30, 120)
    assert status._active['job']['stages'] == {'vocals': 'running'} and status._active['job']['progress'] == 0.25
    status.report('gone', {'vocals': 'running'}, 1, 2)  # no such task: nothing happens


def test_cancel_flag_is_per_task_and_raises_at_checkpoints(monkeypatch):
    import pytest
    broker = MagicMock()
    broker.exists.side_effect = lambda key: key == status.CANCEL_PREFIX + 'job'
    monkeypatch.setattr(status, 'broker', broker)
    with pytest.raises(status.TaskCancelled):
        status.check_cancelled('job')
    status.check_cancelled('another-job')
    status.check_cancelled(None)
    broker.exists.side_effect = redis.ConnectionError()
    status.check_cancelled('job')  # an outage never cancels a song


def test_tasks_with_only_a_song_id_get_its_title_from_the_catalog(monkeypatch):
    from managers import catalog
    calls = []
    monkeypatch.setattr(admin, '_NAMES', {})
    monkeypatch.setattr(catalog, 'song', lambda song_id: calls.append(song_id) or (
        {'name': 'Title', 'artists': [{'name': 'Artist'}]} if song_id == 'song' else None))
    tasks = [{'id': '1', 'track_id': 'song'}, {'id': '2', 'track_id': 'new'}, {'id': '3', 'track_id': 'song', 'title': 'Kept'},
             {'id': '4', 'track_id': 'song'}]
    admin._name_songs(tasks)
    assert tasks[0]['title'] == 'Title' and tasks[0]['artists'] == ['Artist'] and tasks[3]['title'] == 'Title'
    assert 'title' not in tasks[1] and tasks[2]['title'] == 'Kept'
    assert calls == ['song', 'new']  # one lookup per song, remembered


def test_health_never_looks_up_song_titles(monkeypatch):
    broker = MagicMock()
    broker.scan_iter.return_value = []
    broker.pipeline.return_value.execute.return_value = [[], 0]
    monkeypatch.setattr(status, 'broker', broker)
    monkeypatch.setattr(admin, '_name_songs', MagicMock(side_effect=AssertionError('health must stay a Redis read')))
    admin.worker_status()


def test_sung_language_is_detected_once_per_file(monkeypatch, tmp_path):
    from services import transcribe
    vocal = tmp_path / 'vocal.mp3'
    vocal.write_bytes(b'x' * 10)
    calls = []
    monkeypatch.setattr(transcribe, '_sung_languages', {})
    monkeypatch.setattr(transcribe, '_detect_sung_language', lambda path: calls.append(path) or 'zh')
    assert transcribe.sung_language(str(vocal)) == 'zh' and transcribe.sung_language(str(vocal)) == 'zh'
    assert len(calls) == 1
    vocal.write_bytes(b'longer than before')  # a redone separation is a new file
    transcribe.sung_language(str(vocal))
    assert len(calls) == 2
    assert transcribe.sung_language(str(tmp_path / 'missing.mp3')) is None


def test_with_melodies_off_none_is_requested_and_the_client_is_told_there_are_no_notes(monkeypatch):
    from routes import track
    monkeypatch.setattr(track, 'MELODY_ENABLED', False)
    monkeypatch.setattr(track, 'get_midi_path', lambda name: None)
    assert not track._should_request_melody('song')
    assert track.get_midi('song').status_code == 404


def test_running_tasks_carry_their_start_and_stage_times(monkeypatch):
    monkeypatch.setattr(status, '_active', {'job': {'id': 'job'}})
    monkeypatch.setattr(status, '_changed', MagicMock())
    status.report('job', {'vocals': 'running'}, 1, 4, {'vocals': {'start': 100.0, 'took': None}})
    assert status._active['job']['times'] == {'vocals': {'start': 100.0, 'took': None}}
    broker = MagicMock()
    broker.scan_iter.return_value = []
    broker.pipeline.return_value.execute.return_value = [[], 0]
    monkeypatch.setattr(status, 'broker', broker)
    assert status.snapshot()['now'] > 0
