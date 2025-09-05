;; Floodwatch Reward System - Community Incentive Token Management
;; Manages FW token distribution and community rewards

;; ================================
;; CONSTANTS & ERROR CODES
;; ================================

(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-insufficient-balance (err u203))
(define-constant err-invalid-amount (err u204))
(define-constant err-already-claimed (err u205))
(define-constant err-milestone-not-met (err u206))
(define-constant err-reward-cooldown (err u207))
(define-constant err-invalid-proposal (err u208))
(define-constant err-voting-closed (err u209))
(define-constant err-invalid-input (err u210))

;; Token constants
(define-constant token-symbol "FW")
(define-constant token-name "FloodWatch")
(define-constant token-decimals u6)
(define-constant initial-supply u1000000000000) ;; 1M FW tokens

;; Reward amounts (in micro-tokens)
(define-constant base-inspection-reward u10000000)  ;; 10 FW
(define-constant new-location-bonus u5000000)      ;; 5 FW
(define-constant quality-multiplier-max u2000000)  ;; 2x max
(define-constant validation-reward u3000000)       ;; 3 FW
(define-constant critical-alert-bonus u15000000)   ;; 15 FW
(define-constant municipal-response-bonus u5000000) ;; 5 FW

;; Milestone thresholds
(define-constant milestone-streak-daily u7)     ;; 7 days
(define-constant milestone-streak-weekly u30)   ;; 30 days
(define-constant milestone-inspections-10 u10)
(define-constant milestone-inspections-50 u50)
(define-constant milestone-inspections-100 u100)

;; Time constants
(define-constant reward-cooldown-period u144)  ;; ~24 hours
(define-constant voting-period u2160)          ;; ~15 days
(define-constant proposal-deposit u1000000)    ;; 1 FW to create proposal

;; ================================
;; DATA STRUCTURES
;; ================================

;; Token balances
(define-map token-balances
  principal
  uint
)

;; Reward history and tracking
(define-map reward-history
  principal
  {
    total-earned: uint,
    last-reward-block: uint,
    inspection-rewards: uint,
    validation-rewards: uint,
    milestone-rewards: uint,
    bonus-rewards: uint
  }
)

;; Inspector milestone tracking
(define-map milestones
  principal
  {
    daily-streak: uint,
    longest-streak: uint,
    total-inspections: uint,
    quality-average: uint,
    locations-covered: uint,
    last-activity: uint
  }
)

;; Claimed milestone rewards
(define-map milestone-claims
  {inspector: principal, milestone-type: (string-ascii 50)}
  {
    claimed: bool,
    claimed-at: uint,
    reward-amount: uint
  }
)

;; Community governance proposals
(define-map governance-proposals
  uint
  {
    proposer: principal,
    title: (string-ascii 200),
    description: (string-ascii 500),
    proposal-type: (string-ascii 50),
    proposed-value: uint,
    created-at: uint,
    voting-ends: uint,
    votes-for: uint,
    votes-against: uint,
    total-voters: uint,
    executed: bool
  }
)

;; Voting records
(define-map votes
  {proposal-id: uint, voter: principal}
  {
    vote: bool, ;; true for yes, false for no
    voting-power: uint,
    voted-at: uint
  }
)

;; Staking for validation participation
(define-map validator-stakes
  principal
  {
    staked-amount: uint,
    staked-at: uint,
    earned-rewards: uint,
    slash-count: uint
  }
)

;; Quality score tracking
(define-map quality-scores
  principal
  {
    accuracy-rating: uint,
    validation-success: uint,
    community-feedback: uint,
    municipal-confirmation: uint,
    overall-quality: uint
  }
)

;; ================================
;; DATA VARIABLES
;; ================================

(define-data-var total-supply uint initial-supply)
(define-data-var next-proposal-id uint u1)
(define-data-var community-treasury uint u0)
(define-data-var reward-pool uint u0)
(define-data-var total-rewards-distributed uint u0)
(define-data-var minimum-stake-amount uint u1000000) ;; 1 FW
(define-data-var base-reward-rate uint base-inspection-reward)

;; ================================
;; PRIVATE FUNCTIONS
;; ================================

;; Calculate quality-based reward multiplier
(define-private (calculate-quality-multiplier (inspector principal))
  (match (map-get? quality-scores inspector)
    scores
      (let (
        (overall-quality (get overall-quality scores))
        (multiplier (/ (* overall-quality u2000000) u1000)) ;; Max 2x multiplier
      )
        (if (> multiplier quality-multiplier-max) quality-multiplier-max multiplier)
      )
    u1000000 ;; Default 1x multiplier
  )
)

;; Update inspector milestone progress
(define-private (update-milestones (inspector principal))
  (let (
    (current-milestones (default-to 
      {daily-streak: u0, longest-streak: u0, total-inspections: u0, quality-average: u500, locations-covered: u0, last-activity: u0}
      (map-get? milestones inspector)
    ))
    (blocks-since-last (- stacks-block-height (get last-activity current-milestones)))
    (new-streak (if (<= blocks-since-last u144) ;; Within 24 hours
      (+ (get daily-streak current-milestones) u1)
      u1
    ))
  )
    (map-set milestones inspector
      (merge current-milestones {
        daily-streak: new-streak,
        longest-streak: (if (> new-streak (get longest-streak current-milestones)) new-streak (get longest-streak current-milestones)),
        total-inspections: (+ (get total-inspections current-milestones) u1),
        last-activity: stacks-block-height
      })
    )
  )
)

;; Transfer tokens between accounts
(define-private (token-transfer (sender principal) (recipient principal) (amount uint))
  (let (
    (sender-balance (default-to u0 (map-get? token-balances sender)))
    (recipient-balance (default-to u0 (map-get? token-balances recipient)))
  )
    (asserts! (>= sender-balance amount) err-insufficient-balance)
    
    (map-set token-balances sender (- sender-balance amount))
    (map-set token-balances recipient (+ recipient-balance amount))
    (ok true)
  )
)

;; Mint new tokens (admin only)
(define-private (mint-tokens (recipient principal) (amount uint))
  (let ((current-balance (default-to u0 (map-get? token-balances recipient))))
    (map-set token-balances recipient (+ current-balance amount))
    (var-set total-supply (+ (var-get total-supply) amount))
    (ok true)
  )
)

;; Check if inspector is eligible for reward
(define-private (eligible-for-reward (inspector principal))
  (let (
    (reward-data (default-to
      {total-earned: u0, last-reward-block: u0, inspection-rewards: u0, validation-rewards: u0, milestone-rewards: u0, bonus-rewards: u0}
      (map-get? reward-history inspector)
    ))
  )
    (>= (- stacks-block-height (get last-reward-block reward-data)) reward-cooldown-period)
  )
)

;; ================================
;; TOKEN FUNCTIONS
;; ================================

;; Get token balance
(define-read-only (get-balance (account principal))
  (default-to u0 (map-get? token-balances account))
)

;; Get token info
(define-read-only (get-token-info)
  {
    name: token-name,
    symbol: token-symbol,
    decimals: token-decimals,
    total-supply: (var-get total-supply)
  }
)

;; Transfer tokens
(define-public (transfer (recipient principal) (amount uint))
  (begin
    (asserts! (> amount u0) err-invalid-amount)
    (token-transfer tx-sender recipient amount)
  )
)

;; ================================
;; REWARD DISTRIBUTION
;; ================================

;; Distribute inspection reward
(define-public (distribute-inspection-reward 
  (inspector principal)
  (inspection-quality uint)
  (is-new-location bool)
  (is-critical-condition bool)
)
  (let (
    (base-reward (var-get base-reward-rate))
    (quality-multiplier (calculate-quality-multiplier inspector))
    (location-bonus (if is-new-location new-location-bonus u0))
    (critical-bonus (if is-critical-condition critical-alert-bonus u0))
    (total-reward (+ base-reward location-bonus critical-bonus (/ (* base-reward quality-multiplier) u1000000)))
    (current-history (default-to
      {total-earned: u0, last-reward-block: u0, inspection-rewards: u0, validation-rewards: u0, milestone-rewards: u0, bonus-rewards: u0}
      (map-get? reward-history inspector)
    ))
  )
    ;; Only contract can call this (in real implementation, would check caller authority)
    (asserts! (eligible-for-reward inspector) err-reward-cooldown)
    
    ;; Mint and distribute tokens
    (unwrap-panic (mint-tokens inspector total-reward))
    
    ;; Update reward history
    (map-set reward-history inspector
      (merge current-history {
        total-earned: (+ (get total-earned current-history) total-reward),
        last-reward-block: stacks-block-height,
        inspection-rewards: (+ (get inspection-rewards current-history) total-reward)
      })
    )
    
    ;; Update milestones
    (update-milestones inspector)
    
    ;; Update system stats
    (var-set total-rewards-distributed (+ (var-get total-rewards-distributed) total-reward))
    (var-set reward-pool (+ (var-get reward-pool) total-reward))
    
    (ok total-reward)
  )
)

;; Distribute validation reward
(define-public (distribute-validation-reward (validator principal) (accuracy-bonus uint))
  (let (
    (base-reward validation-reward)
    (total-reward (+ base-reward accuracy-bonus))
    (current-history (default-to
      {total-earned: u0, last-reward-block: u0, inspection-rewards: u0, validation-rewards: u0, milestone-rewards: u0, bonus-rewards: u0}
      (map-get? reward-history validator)
    ))
  )
    ;; Mint and distribute tokens
    (unwrap-panic (mint-tokens validator total-reward))
    
    ;; Update reward history
    (map-set reward-history validator
      (merge current-history {
        total-earned: (+ (get total-earned current-history) total-reward),
        validation-rewards: (+ (get validation-rewards current-history) total-reward)
      })
    )
    
    (var-set total-rewards-distributed (+ (var-get total-rewards-distributed) total-reward))
    (ok total-reward)
  )
)

;; ================================
;; MILESTONE REWARDS
;; ================================

;; Claim milestone reward
(define-public (claim-milestone-reward (milestone-type (string-ascii 50)))
  (let (
    (inspector-milestones (unwrap! (map-get? milestones tx-sender) err-not-found))
    (claim-key {inspector: tx-sender, milestone-type: milestone-type})
    (already-claimed (match (map-get? milestone-claims claim-key)
      existing-claim (get claimed existing-claim)
      false
    ))
  )
    (asserts! (not already-claimed) err-already-claimed)
    
    (let ((reward-amount (calculate-milestone-reward milestone-type inspector-milestones)))
      (asserts! (> reward-amount u0) err-milestone-not-met)
      
      ;; Mint and distribute milestone reward
      (unwrap-panic (mint-tokens tx-sender reward-amount))
      
      ;; Record claim
      (map-set milestone-claims claim-key {
        claimed: true,
        claimed-at: stacks-block-height,
        reward-amount: reward-amount
      })
      
      ;; Update reward history
      (let (
        (current-history (default-to
          {total-earned: u0, last-reward-block: u0, inspection-rewards: u0, validation-rewards: u0, milestone-rewards: u0, bonus-rewards: u0}
          (map-get? reward-history tx-sender)
        ))
      )
        (map-set reward-history tx-sender
          (merge current-history {
            total-earned: (+ (get total-earned current-history) reward-amount),
            milestone-rewards: (+ (get milestone-rewards current-history) reward-amount)
          })
        )
      )
      
      (ok reward-amount)
    )
  )
)

;; Calculate milestone reward amount
(define-private (calculate-milestone-reward (milestone-type (string-ascii 50)) (milestone-data {daily-streak: uint, longest-streak: uint, total-inspections: uint, quality-average: uint, locations-covered: uint, last-activity: uint}))
  (if (is-eq milestone-type "DAILY_STREAK_7")
    (if (>= (get daily-streak milestone-data) milestone-streak-daily) u20000000 u0) ;; 20 FW
    (if (is-eq milestone-type "DAILY_STREAK_30")
      (if (>= (get daily-streak milestone-data) milestone-streak-weekly) u100000000 u0) ;; 100 FW
      (if (is-eq milestone-type "INSPECTIONS_10")
        (if (>= (get total-inspections milestone-data) milestone-inspections-10) u30000000 u0) ;; 30 FW
        (if (is-eq milestone-type "INSPECTIONS_50")
          (if (>= (get total-inspections milestone-data) milestone-inspections-50) u200000000 u0) ;; 200 FW
          (if (is-eq milestone-type "INSPECTIONS_100")
            (if (>= (get total-inspections milestone-data) milestone-inspections-100) u500000000 u0) ;; 500 FW
            u0
          )
        )
      )
    )
  )
)

;; ================================
;; STAKING SYSTEM
;; ================================

;; Stake tokens for validation participation
(define-public (stake-for-validation (amount uint))
  (let (
    (current-balance (get-balance tx-sender))
    (current-stake (default-to
      {staked-amount: u0, staked-at: u0, earned-rewards: u0, slash-count: u0}
      (map-get? validator-stakes tx-sender)
    ))
  )
    (asserts! (>= amount (var-get minimum-stake-amount)) err-invalid-amount)
    (asserts! (>= current-balance amount) err-insufficient-balance)
    
    ;; Transfer tokens to staking
    (try! (token-transfer tx-sender contract-owner amount))
    
    ;; Update stake record
    (map-set validator-stakes tx-sender
      (merge current-stake {
        staked-amount: (+ (get staked-amount current-stake) amount),
        staked-at: stacks-block-height
      })
    )
    
    (ok true)
  )
)

;; Unstake tokens
(define-public (unstake-tokens (amount uint))
  (let (
    (current-stake (unwrap! (map-get? validator-stakes tx-sender) err-not-found))
  )
    (asserts! (>= (get staked-amount current-stake) amount) err-insufficient-balance)
    
    ;; Return staked tokens
    (try! (token-transfer contract-owner tx-sender amount))
    
    ;; Update stake record
    (map-set validator-stakes tx-sender
      (merge current-stake {
        staked-amount: (- (get staked-amount current-stake) amount)
      })
    )
    
    (ok true)
  )
)

;; ================================
;; GOVERNANCE
;; ================================

;; Create governance proposal
(define-public (create-proposal 
  (title (string-ascii 200))
  (description (string-ascii 500))
  (proposal-type (string-ascii 50))
  (proposed-value uint)
)
  (let (
    (proposal-id (var-get next-proposal-id))
    (proposer-balance (get-balance tx-sender))
  )
    (asserts! (>= proposer-balance proposal-deposit) err-insufficient-balance)
    (asserts! (> (len title) u0) err-invalid-input)
    
    ;; Charge proposal deposit
    (try! (token-transfer tx-sender contract-owner proposal-deposit))
    
    ;; Create proposal
    (map-set governance-proposals proposal-id {
      proposer: tx-sender,
      title: title,
      description: description,
      proposal-type: proposal-type,
      proposed-value: proposed-value,
      created-at: stacks-block-height,
      voting-ends: (+ stacks-block-height voting-period),
      votes-for: u0,
      votes-against: u0,
      total-voters: u0,
      executed: false
    })
    
    (var-set next-proposal-id (+ proposal-id u1))
    (ok proposal-id)
  )
)

;; Vote on proposal
(define-public (vote-on-proposal (proposal-id uint) (vote-yes bool))
  (let (
    (proposal (unwrap! (map-get? governance-proposals proposal-id) err-not-found))
    (voter-balance (get-balance tx-sender))
    (vote-key {proposal-id: proposal-id, voter: tx-sender})
  )
    (asserts! (< stacks-block-height (get voting-ends proposal)) err-voting-closed)
    (asserts! (is-none (map-get? votes vote-key)) err-already-claimed) ;; Already voted
    (asserts! (> voter-balance u0) err-insufficient-balance)
    
    ;; Record vote
    (map-set votes vote-key {
      vote: vote-yes,
      voting-power: voter-balance,
      voted-at: stacks-block-height
    })
    
    ;; Update proposal vote counts
    (map-set governance-proposals proposal-id
      (merge proposal {
        votes-for: (if vote-yes (+ (get votes-for proposal) voter-balance) (get votes-for proposal)),
        votes-against: (if vote-yes (get votes-against proposal) (+ (get votes-against proposal) voter-balance)),
        total-voters: (+ (get total-voters proposal) u1)
      })
    )
    
    (ok true)
  )
)

;; ================================
;; READ-ONLY FUNCTIONS
;; ================================

;; Get reward history
(define-read-only (get-reward-history (inspector principal))
  (map-get? reward-history inspector)
)

;; Get milestone progress
(define-read-only (get-milestones (inspector principal))
  (map-get? milestones inspector)
)

;; Get milestone claim status
(define-read-only (get-milestone-claim (inspector principal) (milestone-type (string-ascii 50)))
  (map-get? milestone-claims {inspector: inspector, milestone-type: milestone-type})
)

;; Get governance proposal
(define-read-only (get-proposal (proposal-id uint))
  (map-get? governance-proposals proposal-id)
)

;; Get vote record
(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes {proposal-id: proposal-id, voter: voter})
)

;; Get staking info
(define-read-only (get-stake-info (validator principal))
  (map-get? validator-stakes validator)
)

;; Get system statistics
(define-read-only (get-reward-stats)
  {
    total-supply: (var-get total-supply),
    total-distributed: (var-get total-rewards-distributed),
    community-treasury: (var-get community-treasury),
    reward-pool: (var-get reward-pool),
    base-reward-rate: (var-get base-reward-rate)
  }
)
