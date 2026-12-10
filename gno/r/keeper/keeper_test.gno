package keeper

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/tapsterns/tapster/v0"
)

var (
	ownerAddr  = testutils.TestAddress("owner")
	mallory    = testutils.TestAddress("mallory")
	anyone     = testutils.TestAddress("anyone")
	keeperAddr = address("") // set in setup
)

var clock int64

func setup(cur realm, t *testing.T) {
	owner = ownerAddr
	keeperAddr = cur.Address()
	if tapster.Admin() != keeperAddr {
		// The oracle's source ships with a placeholder admin; take it over.
		testing.SetRealm(testing.NewUserRealm(tapster.Admin()))
		tapster.TransferAdmin(cross(cur), keeperAddr)
	}
}

func TestTimelock(cur realm, t *testing.T) {
	setup(cur, t)
	uassert.Equal(t, keeperAddr, tapster.Admin())
	uassert.Equal(t, keeperAddr, Address())

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsContains(t, cur, "owner only", func(cur realm) { ProposeProtocol(cur, 5000000, 3600, "") })
	uassert.AbortsContains(t, cur, "owner only", func(cur realm) { Pause(cur, "GNOT-USD", "") })

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	id := ProposeProtocol(cross(cur), 5000000, 3600, "raise the minimum stake")
	uassert.Equal(t, 1, Pending())
	if !strings.Contains(Render(""), "minimum stake 5.000000 GNOT") { t.Fatal(Render("")) }

	// Too early, for anyone.
	testing.SetRealm(testing.NewUserRealm(anyone))
	uassert.AbortsContains(t, cur, "timelock", func(cur realm) { Execute(cur, id) })
	uassert.Equal(t, int64(1000000), tapster.MinStake())

	// After the delay, anyone can execute it.
	testing.SkipHeights(DelaySecs/5 + 10)
	Execute(cross(cur), id)
	uassert.Equal(t, int64(5000000), tapster.MinStake())
	uassert.Equal(t, 0, Pending())
	uassert.AbortsContains(t, cur, "executed", func(cur realm) { Execute(cur, id) })
}

func TestCancelPauseAndLapse(cur realm, t *testing.T) {
	setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(ownerAddr))

	// Emergency pause is immediate; reopening waits.
	Pause(cross(cur), "BTC-USD", "exchange outage")
	_, _, ok := tapster.PriceFresh("BTC-USD", 1<<40)
	_ = ok
	uassert.True(t, strings.Contains(Render(""), "BTC-USD paused"))
	un := ProposeUnpause(cross(cur), "BTC-USD", "sources back")

	c := ProposeOwner(cross(cur), mallory, "oops")
	Cancel(cross(cur), c)
	uassert.AbortsContains(t, cur, "cancelled", func(cur realm) { Execute(cur, c) })

	testing.SkipHeights(DelaySecs/5 + 10)
	testing.SetRealm(testing.NewUserRealm(anyone))
	Execute(cross(cur), un)

	// A proposal left past the grace window lapses.
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	l := ProposeParams(cross(cur), "ETH-USD", 600, 2, 100, 500, 500, 2000, "")
	testing.SkipHeights((DelaySecs+GraceSecs)/5 + 100)
	uassert.AbortsContains(t, cur, "lapsed", func(cur realm) { Execute(cur, l) })

	// Ownership moves only through the timelock, then the old owner is out.
	o := ProposeOwner(cross(cur), anyone, "hand over")
	testing.SkipHeights(DelaySecs/5 + 10)
	Execute(cross(cur), o)
	uassert.Equal(t, anyone, Owner())
	uassert.AbortsContains(t, cur, "owner only", func(cur realm) { ProposeUnpause(cur, "BTC-USD", "") })
}
