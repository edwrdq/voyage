# frozen_string_literal: true

require "test_helper"
require "support/slack_drop_steps"

class SlackDropMinigamesTest < ActionDispatch::IntegrationTest
  include SlackDropSteps

  teardown { Flipper.disable(:slack_drop_games) }

  setup do
    Flipper.enable(:slack_drop_games)
    @opened = record_requests("views.open", view: { id: "V1" })
    @view_updates = record_requests("views.update")
    @alice = create_user(slack_id: "UALICE")
    @bob = create_user(slack_id: "UBOB")
  end

  test "a coin flip can be retried until it's won, and the winner is paid" do
    drop = make_drop("coins", "coin_flip")
    assert_equal %w[section actions], @posted.last["blocks"].pluck("type")

    claim(drop, "UALICE")
    assert_equal "trigger-UALICE", @opened.last["trigger_id"]
    assert_nil drop.reload.claimed_at
    save_artifact("game_coin_flip", @opened.last["view"])

    30.times do
      press(shown_view, "heads", "UALICE")
      break if drop.reload.claimed?

      assert_includes shown_text, "Wrong side!"
    end

    assert_equal @alice, drop.reload.claimed_by
    assert_equal 2, @alice.ledger_entries.slack_drop.sum(:coins)
    assert_includes shown_text, "You've won 2 coins."
    save_artifact("game_won", shown_view)
  end

  test "the first person to solve wins, and someone still playing is told it's gone" do
    drop = make_drop("coins", "customs")
    claim(drop, "UALICE")
    alices_view = @opened.last["view"]
    save_artifact("game_customs", alices_view)
    claim(drop, "UBOB")
    bobs_view = @opened.last["view"]

    perform_enqueued_jobs { submit(bobs_view, customs_answers(drop, "UBOB"), "UBOB") }
    assert_equal "update", response.parsed_body["response_action"]
    assert_equal @bob, drop.reload.claimed_by
    assert_includes Slack::Blocks.fallback(@updates.last["blocks"]), "Claimed by <@UBOB>"

    submit(alices_view, customs_answers(drop, "UALICE"), "UALICE")
    assert_includes response.parsed_body["view"].to_json, "Someone already claimed this drop"
    assert_equal 0, @alice.ledger_entries.slack_drop.count

    submit(bobs_view, customs_answers(drop, "UBOB"), "UBOB")
    assert_includes response.parsed_body["view"].to_json, "You've won 2 coins."
    assert_equal 1, @bob.ledger_entries.slack_drop.count
  end

  test "typing YES to affirm claims the prize, and any other word can be retried" do
    drop = make_drop("coins", "affirm")
    claim(drop, "UALICE")
    view = @opened.last["view"]
    assert_equal "In 2027, 2 coins will be coming your way", view["blocks"].first.dig("text", "text")
    assert_equal "Type YES to affirm", view["blocks"].last.dig("label", "text")
    save_artifact("game_affirm", view)

    submit(view, { "word" => "no" }, "UALICE")
    retry_view = response.parsed_body["view"]
    assert_includes retry_view.to_json, "That's not the word."
    assert_nil drop.reload.claimed_at
    save_artifact("game_affirm_retry", retry_view)

    submit(retry_view, { "word" => " yes " }, "UALICE")
    assert_includes response.parsed_body["view"].to_json, "You've won 2 coins."
    assert_equal @alice, drop.reload.claimed_by
    assert_equal 2, @alice.ledger_entries.slack_drop.sum(:coins)

    gem_drop = make_drop("gem", "affirm")
    claim(gem_drop, "UALICE")
    gem_view = @opened.last["view"]
    assert_equal "In 2027, a gem will be coming your way", gem_view["blocks"].first.dig("text", "text")
    submit(gem_view, { "word" => "YES" }, "UALICE")
    assert_equal @alice, gem_drop.reload.claimed_by
    assert_equal 1, @alice.ledger_entries.slack_drop.sum(:gems)
  end

  test "a wrong captcha deals a new round, and the answer never reaches Slack" do
    drop = make_drop("coins", "captcha")
    claim(drop, "UALICE")
    view = @opened.last["view"]
    attempt = drop.attempts.sole
    assert_equal "#{attempt.id}:1", view["private_metadata"]
    image = view["blocks"].find { it["type"] == "image" }
    path = URI(image["image_url"]).path
    assert_path_exists Rails.public_path.join(path.delete_prefix("/"))
    save_artifact("game_captcha", view)

    deal_captcha(attempt, [ 2, 3 ])
    2.times { press(view, "1", "UALICE") }
    assert_equal [ 1 ], attempt.reload.puzzle["picked"], "a double click must not clear the square"
    assert_equal "Verify", shown_view.dig("submit", "text")
    save_artifact("game_captcha_picked", shown_view)
    press(shown_view, "1", "UALICE")
    assert_empty attempt.reload.puzzle["picked"]
    assert_equal "Skip", shown_view.dig("submit", "text")

    submit(shown_view, {}, "UALICE")
    retry_view = response.parsed_body["view"]
    assert_includes retry_view.to_json, "Not quite!"
    assert_equal "#{attempt.id}:2", retry_view["private_metadata"]

    deal_captcha(attempt.reload, [ 2, 3 ])
    press(view, "3", "UALICE")
    assert_nil attempt.reload.puzzle["picked"], "a press from the first round must not count in the second"
    press(retry_view, "3", "UALICE")
    press(shown_view, "2", "UALICE")
    submit(view, {}, "UALICE")
    assert_nil drop.reload.claimed_at, "a window from the first round must not be checked in the second"

    submit(shown_view, {}, "UALICE")
    assert_equal @alice, drop.reload.claimed_by
  end

  test "a captcha without the object is won with Skip" do
    drop = make_drop("coins", "captcha")
    claim(drop, "UALICE")
    deal_captcha(drop.attempts.sole, [])
    assert_equal "Skip", @opened.last.dig("view", "submit", "text")

    submit(@opened.last["view"], {}, "UALICE")

    assert_equal @alice, drop.reload.claimed_by
  end

  test "chest memory hides the symbols after three seconds" do
    drop = make_drop("gem", "memory")
    freeze_time
    claim(drop, "UALICE")
    attempt = drop.attempts.sole
    assert_enqueued_with(job: SlackDropHideSymbolsJob, args: [ attempt.id, 1, "V1" ],
                         at: SlackDrop::Memory::SHOWN_FOR.from_now)
    save_artifact("game_memory_shown", @opened.last["view"])

    SlackDropHideSymbolsJob.perform_now(attempt.id, 1, "V1")
    assert_includes shown_text, "press the three symbols"
    save_artifact("game_memory_hidden", shown_view)

    wrong = SlackDrop::Memory::SYMBOLS.keys.without(attempt.reload.puzzle["symbols"].first).first
    unpressed_view = shown_view
    2.times { press(unpressed_view, wrong, "UALICE") }
    assert_equal [ wrong ], attempt.reload.puzzle["pressed"], "a double click must count once"
    2.times { press(shown_view, wrong, "UALICE") }
    assert_includes shown_text, "That order wasn't right"
    assert_enqueued_with(job: SlackDropHideSymbolsJob, args: [ attempt.id, 2, "V1" ])

    press(shown_view, SlackDrop::Memory::HIDE, "UALICE")
    attempt.reload.puzzle["symbols"].each { |symbol| press(shown_view, symbol, "UALICE") }

    assert_equal @alice, drop.reload.claimed_by
    assert_equal 1, @alice.ledger_entries.slack_drop.sum(:gems)
    assert_equal 0, @alice.ledger_entries.slack_drop.sum(:coins)
  end

  test "the dig site gives hints and moves the prize after five misses" do
    drop = make_drop("message_boat", "dig")
    claim(drop, "UALICE")
    attempt = drop.attempts.sole
    attempt.update!(puzzle: { "treasure" => 0, "dug" => [] })
    assert_includes shown_text, "There's a message boat hidden"

    press(shown_view, "15", "UALICE")
    assert_includes shown_text, "Nothing there."
    press(shown_view, "10", "UALICE")
    assert_includes shown_text, "Warmer!"
    save_artifact("game_dig", shown_view)
    press(shown_view, "14", "UALICE")
    assert_includes shown_text, "Colder."
    press(shown_view, "11", "UALICE")
    assert_includes shown_text, "No change."
    press(shown_view, "15", "UALICE")
    assert_equal 4, attempt.reload.puzzle["dug"].size, "digging the same square twice must not use a dig"
    press(shown_view, "12", "UALICE")
    assert_includes shown_text, "You're out of digs."
    assert_equal 2, attempt.reload.round

    press(shown_view, attempt.puzzle["treasure"].to_s, "UALICE")
    assert_equal @alice, drop.reload.claimed_by
    assert_equal 1, @alice.reload.message_boats_owned
  end

  test "bait pays nothing and shows how many people pressed it without naming them" do
    drop = make_drop("bait", nil)
    assert_includes @posted.last.to_json, "Claim 2 coins"

    perform_enqueued_jobs do
      claim(drop, "UALICE")
      claim(drop, "UALICE")
      claim(drop, "UBOB")
      claim(drop, "USTRANGER")
    end

    assert_equal [ "mwahahha you fell for my trap" ], @ephemerals.pluck("text").uniq
    assert_equal 3, @updates.size
    assert_includes @updates.first.to_json, "1 person has fallen for this."
    assert_includes @updates.last.to_json, "3 people have fallen for this."
    assert_no_match(/UALICE|UBOB|USTRANGER/, @updates.to_json)
    assert_nil drop.reload.claimed_at
    assert_equal 0, LedgerEntry.slack_drop.count
    save_artifact("bait_message", { ephemeral: @ephemerals.first, updated_drop: @updates.last })

    drop.update_columns(created_at: 25.hours.ago)
    perform_enqueued_jobs { claim(drop, "ULATE") }
    assert_includes @ephemerals.last["text"], "expired"
    assert_equal 3, drop.attempts.count
  end

  test "someone who can't win is refused before the game opens" do
    create_user(slack_id: "UNEW", ysws_eligible: false, verification_status: "pending")
    drop = make_drop("coins", "coin_flip")

    perform_enqueued_jobs { claim(drop, "UNEW") }

    assert_empty @opened
    assert_match(/verif/i, @ephemerals.last["text"])
  end

  test "each prize has its own limit" do
    with_shells do
      win("shells", 20)
      win("shells", 20)
      assert_equal 40, @alice.shells
      assert_refused("shells", 10, "40 silver shells")

      win("message_boat")
      assert_refused("message_boat", 0, "already won a message boat")
      SlackDrop.prize_message_boat.update_all(claimed_at: 8.days.ago)
      @alice.update!(message_boats_owned: MessageBoat::MAX_OWNED)
      assert_refused("message_boat", 0, "unlaunched message boats")

      win("gem")
      SlackDrop.prize_gem.update_all(claimed_at: 29.days.ago)
      assert_refused("gem", 0, "already won a gem")

      SlackDrop.prize_shells.update_all(claimed_at: 8.days.ago)
      win("shells", 10)
    end
  end

  test "someone else's game can't be played" do
    drop = make_drop("coins", "customs")
    claim(drop, "UALICE")

    submit(@opened.last["view"], customs_answers(drop, "UALICE"), "UBOB")

    assert_response :success
    assert_empty response.body
    assert_nil drop.reload.claimed_at
  end

  test "a window that Slack refuses to open is reported to the person who pressed" do
    stub_slack("views.open", ok: false, error: "expired_trigger_id")
    drop = make_drop("coins", "coin_flip")

    perform_enqueued_jobs { claim(drop, "UALICE") }

    assert_response :success
    assert_includes @ephemerals.last["text"], "The game window didn't open."
  end

  test "a closed game window doesn't fail the press or the job" do
    drop = make_drop("coins", "memory")
    claim(drop, "UALICE")
    stub_slack("views.update", ok: false, error: "not_found")

    press(@opened.last["view"], SlackDrop::Memory::HIDE, "UALICE")

    assert_response :success
    assert drop.attempts.sole.puzzle["hidden"]
  end

  test "message drops roll every prize at its odds, and shells and boats need both flags" do
    assert_equal %w[bait coins gem], rolled_prizes.keys.sort
    with_shells { assert_equal SlackDrop::PRIZE_ODDS.keys.sort, rolled_prizes.keys.sort }

    SlackDrop::GAMES_FOR.each do |prize, games|
      games.each do |game|
        SlackDrop.messages.update_all(created_at: 1.hour.ago)
        drop = with_prize(prize, game) { SlackDrop.drop_for_messages! }
        assert_equal [ prize, game ], [ drop.prize, drop.game ]
      end
    end
  end

  test "the admin page lists each prize and how many people fell for bait" do
    bait = make_drop("bait", nil)
    claim(bait, "UALICE")
    SlackDrop.create!(kind: :messages, channel_id: CHANNEL, prize: :shells, shells: 15, coins: 0, game: :captcha)
    sign_in_as create_user(admin: true)

    get admin_slack_drops_path
    assert_includes response.body, "1 person fell for it"
    assert_includes response.body, "15 silver shells"
    assert_includes response.body, "1 unclaimed · 1 bait"
    save_artifact("admin_slack_drops", response.body, ext: "html")

    get admin_slack_drops_path(status: "unclaimed")
    assert_not_includes response.body, "fell for it"
  end

  private

  def make_drop(prize, game)
    SlackDrop.messages.update_all(created_at: 1.hour.ago)
    drop = with_prize(prize, game) { SlackDrop.drop_for_messages! }
    SlackDropPostJob.perform_now(drop.id)
    drop.reload
  end

  def plain_drop(prize, shells)
    SlackDrop.create!(kind: :messages, channel_id: CHANNEL, message_ts: "1700000000.000001",
                      prize: prize, shells: shells, coins: 0)
  end

  def win(prize, shells = 0)
    drop = plain_drop(prize, shells)
    assert_nil drop.claim("UALICE")
    assert_equal @alice, drop.reload.claimed_by
  end

  def assert_refused(prize, shells, text)
    drop = plain_drop(prize, shells)
    assert_includes drop.claim("UALICE").text, text
    assert_nil drop.reload.claimed_at
  end

  def rolled_prizes = Array.new(3000) { SlackDrop.roll_prize }.tally

  def with_shells
    [ :fairgrounds, :silver_shells ].each { Flipper.enable(it) }
    yield
  ensure
    [ :fairgrounds, :silver_shells ].each { Flipper.disable(it) }
  end

  def shown_view = @view_updates.last&.fetch("view") || @opened.last["view"]

  def shown_text = shown_view["blocks"].filter_map { it.dig("text", "text") }.join("\n")

  # Presses the button whose value ends in `move`.
  def press(view, move, slack_id)
    nested = view["blocks"].flat_map { it["rows"].to_a }.flat_map { it["items"] }.pluck("block")
    button = (view["blocks"] + nested).flat_map { it["elements"].to_a }
                                      .find { it["value"].to_s.split(":").last == move }
    post_interaction(type: "block_actions", user: { id: slack_id },
                     view: { id: "V1", private_metadata: view["private_metadata"] },
                     actions: [ button.slice("action_id", "value") ])
  end

  # Sends the answers in the shape Slack uses for each kind of input.
  def submit(view, answers, slack_id)
    values = view["blocks"].select { it["type"] == "input" }.to_h do |block|
      action_id = block.dig("element", "action_id")
      answer = answers.fetch(action_id)
      state = case block.dig("element", "type")
      when "radio_buttons" then { selected_option: { value: answer } }
      else { value: answer }
      end
      [ block["block_id"], { action_id => state } ]
    end
    post_interaction(type: "view_submission", user: { id: slack_id },
                     view: view.slice("private_metadata", "callback_id").merge(id: "V1", state: { values: values }))
  end

  def customs_answers(drop, slack_id)
    puzzle = drop.attempts.find_by!(slack_id: slack_id).puzzle
    packed = puzzle["packed"].to_h
    { "asked_0" => packed.key?(puzzle["asked"][0]) ? "yes" : "no",
      "asked_1" => packed.key?(puzzle["asked"][1]) ? "yes" : "no",
      "counted" => packed.fetch(puzzle["counted"]).to_s }
  end

  # Swaps the dealt picture for a Mount Blair one with this answer.
  def deal_captcha(attempt, answer)
    picture = SlackDrop::Captcha::ISLANDS.dig("mount-blair", "pictures").find { it["answer"] == answer }
    attempt.update!(puzzle: { "island" => "mount-blair", "file" => picture["file"] })
  end
end
