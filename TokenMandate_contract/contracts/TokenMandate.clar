;; title: TokenMandate
;; version: 1.0.0
;; summary: Token-weighted governance engine for DeFi protocols, L1 networks, and cross-chain DAOs
;; description: A governance contract where voting power is proportional to staked tokens.
;;   Supports proposal creation, token-weighted voting, quorum enforcement,
;;   delegation, and on-chain execution of approved proposals.

;; ============================================================
;; CONSTANTS
;; ============================================================

;; Governance parameters
(define-constant CONTRACT-OWNER tx-sender)
(define-constant PROPOSAL-DURATION u1440)           ;; ~10 days in blocks
(define-constant QUORUM-THRESHOLD u2000)            ;; 20.00% (basis points)
(define-constant APPROVAL-THRESHOLD u5100)          ;; 51.00% (basis points)
(define-constant BASIS-POINTS u10000)
(define-constant MIN-PROPOSAL-STAKE u1000000)       ;; 1 000 000 micro-tokens to propose
(define-constant MAX-TITLE-LENGTH u256)
(define-constant MAX-DESCRIPTION-LENGTH u1024)
(define-constant EXECUTION-DELAY u144)              ;; ~1 day grace period after approval
(define-constant EXECUTION-WINDOW u1440)            ;; ~10 days to execute after delay

;; Proposal statuses
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-PASSED u2)
(define-constant STATUS-REJECTED u3)
(define-constant STATUS-EXECUTED u4)
(define-constant STATUS-EXPIRED u5)
(define-constant STATUS-CANCELLED u6)

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u1000))
(define-constant ERR-ALREADY-INITIALIZED (err u1001))
(define-constant ERR-NOT-INITIALIZED (err u1002))
(define-constant ERR-INSUFFICIENT-STAKE (err u2000))
(define-constant ERR-PROPOSAL-NOT-FOUND (err u2001))
(define-constant ERR-PROPOSAL-NOT-ACTIVE (err u2002))
(define-constant ERR-PROPOSAL-EXPIRED (err u2003))
(define-constant ERR-ALREADY-VOTED (err u2004))
(define-constant ERR-NO-VOTING-POWER (err u2005))
(define-constant ERR-PROPOSAL-STILL-ACTIVE (err u2006))
(define-constant ERR-NOT-PASSED (err u2007))
(define-constant ERR-ALREADY-EXECUTED (err u2008))
(define-constant ERR-EXECUTION-DELAY-NOT-MET (err u2009))
(define-constant ERR-EXECUTION-WINDOW-EXPIRED (err u2010))
(define-constant ERR-NO-STAKE (err u3000))
(define-constant ERR-INSUFFICIENT-BALANCE (err u3001))
(define-constant ERR-SELF-DELEGATION (err u4000))
(define-constant ERR-DELEGATION-LOOP (err u4001))
(define-constant ERR-INVALID-INPUT (err u5000))
(define-constant ERR-ZERO-AMOUNT (err u5001))

;; ============================================================
;; TOKEN DEFINITION
;; ============================================================

(define-fungible-token governance-token)

;; ============================================================
;; DATA VARIABLES
;; ============================================================

(define-data-var proposal-count uint u0)
(define-data-var total-staked uint u0)
(define-data-var contract-initialized bool false)
(define-data-var treasury-balance uint u0)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Staking ledger - tokens locked for governance weight
(define-map stakes
  principal
  { amount: uint }
)

;; Delegation: delegator -> delegate
(define-map delegations
  principal
  { delegate: principal }
)

;; Aggregated delegated power received by a delegate
(define-map delegated-power
  principal
  { power: uint }
)

;; Proposal storage
(define-map proposals
  uint
  {
    proposer: principal,
    title: (string-ascii 256),
    description: (string-ascii 1024),
    start-block: uint,
    end-block: uint,
    votes-for: uint,
    votes-against: uint,
    status: uint,
    total-supply-snapshot: uint,
    executed: bool
  }
)

;; Per-voter record per proposal
(define-map votes
  { proposal-id: uint, voter: principal }
  { amount: uint, support: bool }
)

;; ============================================================
;; PRIVATE FUNCTIONS
;; ============================================================

;; Get a principal's own staked amount (excludes delegated power)
(define-private (get-stake-amount (who principal))
  (default-to u0 (get amount (map-get? stakes who)))
)

;; Get additional power delegated TO a principal
(define-private (get-delegated-power-amount (who principal))
  (default-to u0 (get power (map-get? delegated-power who)))
)

;; Effective voting power = own stake + delegated power received
;; (Delegators who have delegated away lose their own voting power.)
(define-private (get-effective-voting-power (who principal))
  (let (
    (own-stake (get-stake-amount who))
    (extra-power (get-delegated-power-amount who))
    (has-delegated (is-some (map-get? delegations who)))
  )
    (if has-delegated
      extra-power          ;; delegated away own stake, only count incoming
      (+ own-stake extra-power)
    )
  )
)

;; Check if a proposal's voting period has ended
(define-private (is-voting-ended (proposal-id uint))
  (match (map-get? proposals proposal-id)
    proposal (>= burn-block-height (get end-block proposal))
    true
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - ADMIN
;; ============================================================

;; Initialize the contract (one-time setup; mints initial supply to deployer)
(define-public (initialize (initial-supply uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get contract-initialized)) ERR-ALREADY-INITIALIZED)
    (asserts! (> initial-supply u0) ERR-ZERO-AMOUNT)
    (try! (ft-mint? governance-token initial-supply CONTRACT-OWNER))
    (var-set contract-initialized true)
    (ok initial-supply)
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - TOKEN OPERATIONS
;; ============================================================

;; Transfer governance tokens between principals
(define-public (transfer (amount uint) (sender principal) (recipient principal))
  (begin
    (asserts! (is-eq tx-sender sender) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (ft-transfer? governance-token amount sender recipient)
  )
)

;; Mint additional tokens (owner only, for treasury / rewards)
(define-public (mint (amount uint) (recipient principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (ft-mint? governance-token amount recipient)
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - STAKING
;; ============================================================

;; Stake tokens to gain governance weight
(define-public (stake (amount uint))
  (let (
    (current-stake (get-stake-amount tx-sender))
    (new-stake (+ current-stake amount))
  )
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (try! (ft-transfer? governance-token amount tx-sender (as-contract tx-sender)))
    (map-set stakes tx-sender { amount: new-stake })
    (var-set total-staked (+ (var-get total-staked) amount))
    (ok new-stake)
  )
)

;; Unstake tokens (removes governance weight)
(define-public (unstake (amount uint))
  (let (
    (current-stake (get-stake-amount tx-sender))
    (new-stake (- current-stake amount))
  )
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (>= current-stake amount) ERR-INSUFFICIENT-STAKE)
    (try! (as-contract (ft-transfer? governance-token amount tx-sender contract-caller)))
    (map-set stakes tx-sender { amount: new-stake })
    (var-set total-staked (- (var-get total-staked) amount))
    ;; If the user had delegated, reduce delegate's power
    (match (map-get? delegations tx-sender)
      delegation
        (let (
          (delegate (get delegate delegation))
          (current-del-power (get-delegated-power-amount delegate))
          (reduce-by (if (> amount current-del-power) current-del-power amount))
        )
          (map-set delegated-power delegate { power: (- current-del-power reduce-by) })
          (ok new-stake)
        )
      (ok new-stake)
    )
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - DELEGATION
;; ============================================================

;; Delegate your voting power to another principal
(define-public (delegate-to (to principal))
  (let (
    (own-stake (get-stake-amount tx-sender))
    (current-del-power (get-delegated-power-amount to))
  )
    (asserts! (not (is-eq tx-sender to)) ERR-SELF-DELEGATION)
    (asserts! (> own-stake u0) ERR-NO-STAKE)
    ;; Prevent simple two-hop loop: `to` must not already delegate to tx-sender
    (match (map-get? delegations to)
      existing (asserts! (not (is-eq (get delegate existing) tx-sender)) ERR-DELEGATION-LOOP)
      true
    )
    ;; If already delegating to someone else, remove old delegation
    (match (map-get? delegations tx-sender)
      old-del
        (let (
          (old-delegate (get delegate old-del))
          (old-power (get-delegated-power-amount old-delegate))
        )
          (map-set delegated-power old-delegate
            { power: (if (>= old-power own-stake) (- old-power own-stake) u0) })
          true
        )
      true
    )
    ;; Set new delegation
    (map-set delegations tx-sender { delegate: to })
    (map-set delegated-power to { power: (+ current-del-power own-stake) })
    (ok to)
  )
)

;; Remove delegation - reclaim your own voting power
(define-public (revoke-delegation)
  (let (
    (own-stake (get-stake-amount tx-sender))
  )
    (match (map-get? delegations tx-sender)
      delegation
        (let (
          (delegate (get delegate delegation))
          (current-del-power (get-delegated-power-amount delegate))
        )
          (map-delete delegations tx-sender)
          (map-set delegated-power delegate
            { power: (if (>= current-del-power own-stake) (- current-del-power own-stake) u0) })
          (ok true)
        )
      ERR-NO-STAKE
    )
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - PROPOSALS
;; ============================================================

;; Create a new governance proposal
(define-public (create-proposal
    (title (string-ascii 256))
    (description (string-ascii 1024))
  )
  (let (
    (proposer-stake (get-stake-amount tx-sender))
    (new-id (+ (var-get proposal-count) u1))
    (start burn-block-height)
    (end (+ burn-block-height PROPOSAL-DURATION))
    (supply-snapshot (var-get total-staked))
  )
    (asserts! (>= proposer-stake MIN-PROPOSAL-STAKE) ERR-INSUFFICIENT-STAKE)
    (asserts! (> (len title) u0) ERR-INVALID-INPUT)
    (map-set proposals new-id {
      proposer: tx-sender,
      title: title,
      description: description,
      start-block: start,
      end-block: end,
      votes-for: u0,
      votes-against: u0,
      status: STATUS-ACTIVE,
      total-supply-snapshot: supply-snapshot,
      executed: false
    })
    (var-set proposal-count new-id)
    (ok new-id)
  )
)

;; Cast a vote on an active proposal
(define-public (vote (proposal-id uint) (support bool))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
    (voter-power (get-effective-voting-power tx-sender))
  )
    (asserts! (is-eq (get status proposal) STATUS-ACTIVE) ERR-PROPOSAL-NOT-ACTIVE)
    (asserts! (< burn-block-height (get end-block proposal)) ERR-PROPOSAL-EXPIRED)
    (asserts! (is-none (map-get? votes { proposal-id: proposal-id, voter: tx-sender })) ERR-ALREADY-VOTED)
    (asserts! (> voter-power u0) ERR-NO-VOTING-POWER)
    ;; Record vote
    (map-set votes
      { proposal-id: proposal-id, voter: tx-sender }
      { amount: voter-power, support: support }
    )
    ;; Update tallies
    (if support
      (map-set proposals proposal-id
        (merge proposal { votes-for: (+ (get votes-for proposal) voter-power) }))
      (map-set proposals proposal-id
        (merge proposal { votes-against: (+ (get votes-against proposal) voter-power) }))
    )
    (ok voter-power)
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - PROPOSAL FINALIZATION
;; ============================================================

;; Finalize a proposal after the voting period ends
(define-public (finalize-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
    (total-votes (+ (get votes-for proposal) (get votes-against proposal)))
    (supply-snap (get total-supply-snapshot proposal))
    (quorum-met (>= (* total-votes BASIS-POINTS) (* supply-snap QUORUM-THRESHOLD)))
    (approval-met (if (> total-votes u0)
                    (>= (* (get votes-for proposal) BASIS-POINTS) (* total-votes APPROVAL-THRESHOLD))
                    false))
  )
    (asserts! (is-eq (get status proposal) STATUS-ACTIVE) ERR-PROPOSAL-NOT-ACTIVE)
    (asserts! (>= burn-block-height (get end-block proposal)) ERR-PROPOSAL-STILL-ACTIVE)
    (if (and quorum-met approval-met)
      (begin
        (map-set proposals proposal-id (merge proposal { status: STATUS-PASSED }))
        (ok STATUS-PASSED)
      )
      (begin
        (map-set proposals proposal-id (merge proposal { status: STATUS-REJECTED }))
        (ok STATUS-REJECTED)
      )
    )
  )
)

;; Mark a passed proposal as executed (execution delay enforced)
(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
    (end (get end-block proposal))
  )
    (asserts! (is-eq (get status proposal) STATUS-PASSED) ERR-NOT-PASSED)
    (asserts! (not (get executed proposal)) ERR-ALREADY-EXECUTED)
    (asserts! (>= burn-block-height (+ end EXECUTION-DELAY)) ERR-EXECUTION-DELAY-NOT-MET)
    (asserts! (<= burn-block-height (+ end EXECUTION-DELAY EXECUTION-WINDOW)) ERR-EXECUTION-WINDOW-EXPIRED)
    (map-set proposals proposal-id
      (merge proposal { status: STATUS-EXECUTED, executed: true }))
    (ok true)
  )
)

;; Cancel a proposal (proposer or contract owner only, while still active)
(define-public (cancel-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
  )
    (asserts! (is-eq (get status proposal) STATUS-ACTIVE) ERR-PROPOSAL-NOT-ACTIVE)
    (asserts! (or (is-eq tx-sender (get proposer proposal))
                  (is-eq tx-sender CONTRACT-OWNER))
              ERR-NOT-AUTHORIZED)
    (map-set proposals proposal-id (merge proposal { status: STATUS-CANCELLED }))
    (ok true)
  )
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals proposal-id)
)

(define-read-only (get-proposal-count)
  (var-get proposal-count)
)

(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

(define-read-only (get-voter-power (who principal))
  (get-effective-voting-power who)
)

(define-read-only (get-staked-balance (who principal))
  (get-stake-amount who)
)

(define-read-only (get-total-staked)
  (var-get total-staked)
)

(define-read-only (get-token-balance (who principal))
  (ft-get-balance governance-token who)
)

(define-read-only (get-delegation (who principal))
  (map-get? delegations who)
)

(define-read-only (get-delegated-power-for (who principal))
  (get-delegated-power-amount who)
)

(define-read-only (is-initialized)
  (var-get contract-initialized)
)

(define-read-only (get-governance-parameters)
  {
    proposal-duration: PROPOSAL-DURATION,
    quorum-threshold: QUORUM-THRESHOLD,
    approval-threshold: APPROVAL-THRESHOLD,
    min-proposal-stake: MIN-PROPOSAL-STAKE,
    execution-delay: EXECUTION-DELAY,
    execution-window: EXECUTION-WINDOW
  }
)
